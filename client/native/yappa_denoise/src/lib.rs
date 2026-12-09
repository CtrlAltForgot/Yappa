//! Yappa's microphone noise suppressor.
//!
//! A thin C ABI over DeepFilterNet3 (`deep-filter-rt`), loaded at run time by
//! Yappa's WebRTC plugin and called from WebRTC's capture post-processing
//! stage: one mono frame of 10 ms at 48 kHz in, the same frame denoised out,
//! [`yappa_denoise_delay_samples`] later (30 ms).
//!
//! Every entry point catches panics, so a failure in the model can never
//! unwind into the audio thread; the caller then keeps the unprocessed audio.

use std::panic::{AssertUnwindSafe, catch_unwind};
use std::slice;

use deep_filter_rt::tract::{DfParams, DfTract, RuntimeParams};
use ndarray::{Array2, ArrayView2};

/// Bumped whenever a function below changes its signature or meaning.
pub const ABI_VERSION: u32 = 1;

/// The only sample rate the model takes.
pub const SAMPLE_RATE: u32 = 48_000;

pub struct Denoiser {
    model: DfTract,
    output: Array2<f32>,
    scratch: Vec<f32>,
}

impl Denoiser {
    pub fn new() -> Result<Self, String> {
        let params = RuntimeParams::default_with_ch(1);
        let model = DfTract::new(DfParams::default(), &params).map_err(|e| e.to_string())?;
        let hop = model.hop_size;
        Ok(Self {
            model,
            output: Array2::zeros((1, hop)),
            scratch: vec![0.0; hop],
        })
    }

    pub fn frame_size(&self) -> usize {
        self.model.hop_size
    }

    pub fn delay_samples(&self) -> usize {
        self.model.delay()
    }

    /// Caps how far noise is turned down, in dB. 100 and above is unlimited.
    pub fn set_attenuation_limit_db(&mut self, db: f32) {
        self.model.set_atten_lim(db);
    }

    /// Denoises one frame in place. `full_scale` is the value of a full-scale
    /// sample in `samples` (32768 for WebRTC's float buffers, 1 for
    /// normalized audio).
    pub fn process(&mut self, samples: &mut [f32], full_scale: f32) -> Result<(), String> {
        if samples.len() != self.frame_size() {
            return Err(format!(
                "expected {} samples, got {}",
                self.frame_size(),
                samples.len()
            ));
        }
        if !(full_scale.is_finite() && full_scale > 0.0) {
            return Err("full_scale must be positive".to_owned());
        }
        let to_unit = 1.0 / full_scale;
        for (dst, src) in self.scratch.iter_mut().zip(samples.iter()) {
            // A NaN from an upstream stage would poison the model's state.
            *dst = if src.is_finite() { src * to_unit } else { 0.0 };
        }
        let input = ArrayView2::from_shape((1, self.scratch.len()), &self.scratch)
            .map_err(|e| e.to_string())?;
        self.model
            .process(input, self.output.view_mut())
            .map_err(|e| e.to_string())?;
        for (dst, src) in samples.iter_mut().zip(self.output.iter()) {
            *dst = if src.is_finite() {
                (src * full_scale).clamp(-full_scale, full_scale)
            } else {
                0.0
            };
        }
        Ok(())
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn yappa_denoise_abi_version() -> u32 {
    ABI_VERSION
}

/// Loads the model. Takes tens of milliseconds, so never call it on the audio
/// thread. Returns null on failure.
#[unsafe(no_mangle)]
pub extern "C" fn yappa_denoise_create() -> *mut Denoiser {
    match catch_unwind(Denoiser::new) {
        Ok(Ok(denoiser)) => Box::into_raw(Box::new(denoiser)),
        _ => std::ptr::null_mut(),
    }
}

/// # Safety
/// `denoiser` must be null or a pointer from [`yappa_denoise_create`] that
/// has not been destroyed, and no other call may use it at the same time.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn yappa_denoise_destroy(denoiser: *mut Denoiser) {
    if !denoiser.is_null() {
        let boxed = unsafe { Box::from_raw(denoiser) };
        let _ = catch_unwind(AssertUnwindSafe(move || drop(boxed)));
    }
}

/// # Safety
/// See [`yappa_denoise_destroy`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn yappa_denoise_frame_size(denoiser: *const Denoiser) -> u32 {
    match unsafe { denoiser.as_ref() } {
        Some(denoiser) => denoiser.frame_size() as u32,
        None => 0,
    }
}

/// # Safety
/// See [`yappa_denoise_destroy`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn yappa_denoise_delay_samples(denoiser: *const Denoiser) -> u32 {
    match unsafe { denoiser.as_ref() } {
        Some(denoiser) => denoiser.delay_samples() as u32,
        None => 0,
    }
}

/// # Safety
/// See [`yappa_denoise_destroy`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn yappa_denoise_set_attenuation_limit_db(denoiser: *mut Denoiser, db: f32) {
    if let Some(denoiser) = unsafe { denoiser.as_mut() } {
        let _ = catch_unwind(AssertUnwindSafe(|| denoiser.set_attenuation_limit_db(db)));
    }
}

/// Denoises `len` samples in place. Returns 0 on success; on any other value
/// `samples` may be partly written and the caller should stop using this
/// instance.
///
/// # Safety
/// See [`yappa_denoise_destroy`]; `samples` must point to `len` floats.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn yappa_denoise_process(
    denoiser: *mut Denoiser,
    samples: *mut f32,
    len: u32,
    full_scale: f32,
) -> i32 {
    let Some(denoiser) = (unsafe { denoiser.as_mut() }) else {
        return -1;
    };
    if samples.is_null() {
        return -1;
    }
    let samples = unsafe { slice::from_raw_parts_mut(samples, len as usize) };
    match catch_unwind(AssertUnwindSafe(|| denoiser.process(samples, full_scale))) {
        Ok(Ok(())) => 0,
        Ok(Err(_)) => -2,
        Err(_) => -3,
    }
}
