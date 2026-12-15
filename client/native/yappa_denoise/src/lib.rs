//! Yappa's microphone noise suppressor.
//!
//! A thin C ABI over two speech models, loaded at run time by Yappa's WebRTC
//! plugin and called from its model thread: one mono frame of 10 ms at
//! 48 kHz in, the same frame denoised out, [`yappa_denoise_delay_samples`]
//! later.
//!
//! - [`MODEL_BEST`]: DPDFNet (`dpdfnet2_48khz_hr`), the clearest result, 50 ms.
//! - [`MODEL_LIGHT`]: DeepFilterNet3 (`deep-filter-rt`), about a third of the
//!   CPU time, 30 ms. The plugin falls back to it on a PC that cannot keep up
//!   with the best model.
//!
//! Every entry point catches panics, so a failure in a model can never
//! unwind into the audio thread; the caller then keeps the unprocessed audio.

use std::panic::{AssertUnwindSafe, catch_unwind};
use std::slice;

use deep_filter_rt::tract::{DfParams, DfTract, RuntimeParams};
use ndarray::{Array2, ArrayView2};

mod dpdfnet;
pub use dpdfnet::DpdfNet;

/// Bumped whenever a function below changes its signature or meaning.
/// 2: two models, [`yappa_denoise_set_model`] and [`yappa_denoise_model`].
pub const ABI_VERSION: u32 = 2;

/// The only sample rate the models take.
pub const SAMPLE_RATE: u32 = 48_000;

pub const MODEL_BEST: u32 = 0;
pub const MODEL_LIGHT: u32 = 1;

const FRAME: usize = 480;

/// The local-SNR thresholds of the official `deep-filter` tool. The crate's
/// defaults (-10, 30, 20 dB) skip the deep filter whenever the model thinks
/// a frame is clean and silence frames it rates below -10 dB, which on real
/// noisy speech scored worse than no suppression at all (PESQ 1.4 against
/// 2.2 with these, on DeepFilterNet's own test clip mixed at 5 dB SNR).
const DF_MIN_DB_THRESH: f32 = -15.0;
const DF_MAX_DB_ERB_THRESH: f32 = 35.0;
const DF_MAX_DB_DF_THRESH: f32 = 35.0;

pub struct Denoiser {
    best: DpdfNet,
    light: DfTract,
    model: u32,
    output: Array2<f32>,
    scratch: Vec<f32>,
}

impl Denoiser {
    pub fn new() -> Result<Self, String> {
        let params = RuntimeParams::default_with_ch(1).with_thresholds(
            DF_MIN_DB_THRESH,
            DF_MAX_DB_ERB_THRESH,
            DF_MAX_DB_DF_THRESH,
        );
        let light = DfTract::new(DfParams::default(), &params).map_err(|e| e.to_string())?;
        if light.hop_size != FRAME {
            return Err("unexpected DeepFilterNet frame size".to_owned());
        }
        let best = DpdfNet::new().map_err(|e| e.to_string())?;
        Ok(Self {
            best,
            light,
            model: MODEL_BEST,
            output: Array2::zeros((1, FRAME)),
            scratch: vec![0.0; FRAME],
        })
    }

    pub fn frame_size(&self) -> usize {
        FRAME
    }

    pub fn model(&self) -> u32 {
        self.model
    }

    /// Switches model. The newly chosen one starts from silence.
    pub fn set_model(&mut self, model: u32) -> Result<(), String> {
        match model {
            MODEL_BEST => self.best.reset(),
            MODEL_LIGHT => {}
            _ => return Err(format!("unknown model {model}")),
        }
        self.model = model;
        Ok(())
    }

    /// The delay of the current model.
    pub fn delay_samples(&self) -> usize {
        match self.model {
            MODEL_LIGHT => self.light.delay(),
            _ => dpdfnet::DELAY_SAMPLES,
        }
    }

    /// Caps how far noise is turned down, in dB, for both models. 100 and
    /// above is unlimited.
    pub fn set_attenuation_limit_db(&mut self, db: f32) {
        self.light.set_atten_lim(db);
        self.best.set_attenuation_limit_db(db);
    }

    /// Denoises one frame in place. `full_scale` is the value of a full-scale
    /// sample in `samples` (32768 for WebRTC's float buffers, 1 for
    /// normalized audio).
    pub fn process(&mut self, samples: &mut [f32], full_scale: f32) -> Result<(), String> {
        if samples.len() != FRAME {
            return Err(format!("expected {FRAME} samples, got {}", samples.len()));
        }
        if !(full_scale.is_finite() && full_scale > 0.0) {
            return Err("full_scale must be positive".to_owned());
        }
        let to_unit = 1.0 / full_scale;
        for (dst, src) in self.scratch.iter_mut().zip(samples.iter()) {
            // A NaN from an upstream stage would poison the model's state.
            *dst = if src.is_finite() { src * to_unit } else { 0.0 };
        }
        let cleaned: &[f32] = if self.model == MODEL_LIGHT {
            let input = ArrayView2::from_shape((1, FRAME), &self.scratch)
                .map_err(|e| e.to_string())?;
            self.light
                .process(input, self.output.view_mut())
                .map_err(|e| e.to_string())?;
            self.output.as_slice().ok_or("output layout")?
        } else {
            self.best
                .process(&mut self.scratch)
                .map_err(|e| e.to_string())?;
            &self.scratch
        };
        for (dst, src) in samples.iter_mut().zip(cleaned.iter()) {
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

/// Chooses [`MODEL_BEST`] or [`MODEL_LIGHT`]. Returns 0 on success. The
/// model starts from silence, and [`yappa_denoise_delay_samples`] then
/// reports its delay.
///
/// # Safety
/// See [`yappa_denoise_destroy`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn yappa_denoise_set_model(denoiser: *mut Denoiser, model: u32) -> i32 {
    let Some(denoiser) = (unsafe { denoiser.as_mut() }) else {
        return -1;
    };
    match catch_unwind(AssertUnwindSafe(|| denoiser.set_model(model))) {
        Ok(Ok(())) => 0,
        Ok(Err(_)) => -2,
        Err(_) => -3,
    }
}

/// The current model, or `u32::MAX` for a null pointer.
///
/// # Safety
/// See [`yappa_denoise_destroy`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn yappa_denoise_model(denoiser: *const Denoiser) -> u32 {
    match unsafe { denoiser.as_ref() } {
        Some(denoiser) => denoiser.model(),
        None => u32::MAX,
    }
}
