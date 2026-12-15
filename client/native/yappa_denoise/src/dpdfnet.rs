//! DPDFNet (Rika et al., 2026, Apache-2.0), the full-band 48 kHz
//! `dpdfnet2_48khz_hr` streaming model, run on `tract`.
//!
//! The model takes one STFT frame (960-point Vorbis window, 480 hop, 481 bins
//! as real and imaginary parts) plus a flat state vector, and returns the
//! cleaned frame and the next state. This file does the analysis and
//! synthesis around it, the way upstream's `StreamEnhancer` does:
//! one frame of 480 samples in, one frame out, 2400 samples (50 ms) later:
//! 10 ms for the overlap-add plus 40 ms the model looks ahead.

use std::io::Cursor;
use std::sync::Arc;

use realfft::num_complex::Complex32;
use realfft::{ComplexToReal, RealFftPlanner, RealToComplex};
use tract_onnx::prelude::*;

macro_rules! format_err {
    ($($arg:tt)*) => { TractError::msg(format!($($arg)*)) };
}
macro_rules! bail {
    ($($arg:tt)*) => { return Err(format_err!($($arg)*)) };
}

/// The ONNX file as published in `Ceva-IP/DPDFNet` on Hugging Face
/// (`onnx/dpdfnet2_48khz_hr.onnx`, SHA-256
/// 7f0575a5cec0ba4ffd8f8bd657e06d007e4ccdd955d76faab922b9d3291dc14b).
static MODEL: &[u8] = include_bytes!("../models/dpdfnet2_48khz_hr.onnx");

const WIN: usize = 960;
const HOP: usize = 480;
const BINS: usize = WIN / 2 + 1;
/// Frames between a spectrum going in and its cleaned version coming out.
const MODEL_LOOKAHEAD_FRAMES: usize = 4;

pub const DELAY_SAMPLES: usize = HOP + MODEL_LOOKAHEAD_FRAMES * HOP;

// Run as a fresh plan per frame. Reusing one `TypedSimpleState` across
// frames carried hidden values between runs and lowered PESQ from 2.7 to 2.0
// on the test clip; the model's state travels in `state` alone.
type Plan = std::sync::Arc<TypedRunnableModel>;

pub struct DpdfNet {
    model: Plan,
    init_state: Tensor,
    state: Tensor,
    window: Vec<f32>,
    forward: Arc<dyn RealToComplex<f32>>,
    inverse: Arc<dyn ComplexToReal<f32>>,
    /// The previous input frame: each analysis window is it plus the new one.
    previous: Vec<f32>,
    time: Vec<f32>,
    spectrum: Vec<Complex32>,
    scratch_fwd: Vec<Complex32>,
    scratch_inv: Vec<Complex32>,
    /// The input spectra of the last frames, oldest first, for the
    /// attenuation limit: the cleaned spectrum is mixed with the noisy one
    /// from as many frames back as the model looks ahead.
    history: Vec<Vec<Complex32>>,
    overlap: Vec<f32>,
    /// Share of the noisy spectrum mixed back in; 0 is no limit.
    mix: f32,
}

fn metadata(model: &InferenceModel, key: &str) -> TractResult<String> {
    let value = model
        .properties
        .get(&format!("onnx.metadata_props.{key}"))
        .ok_or_else(|| format_err!("model has no {key}"))?;
    Ok(value.try_as_plain_ram()?.to_scalar::<String>()?.clone())
}

fn floats(list: &str) -> TractResult<Vec<f32>> {
    list.split(',')
        .map(|v| v.trim().parse::<f32>().map_err(|e| format_err!("{e}")))
        .collect()
}

/// sin(pi/2 * sin^2(pi (n + 0.5) / N)): squared, it overlaps to exactly 1 at
/// half-window hops, so analysis and synthesis together are transparent.
fn vorbis_window(len: usize) -> Vec<f32> {
    (0..len)
        .map(|n| {
            let s = (std::f32::consts::PI * (n as f32 + 0.5) / len as f32).sin();
            (std::f32::consts::FRAC_PI_2 * s * s).sin()
        })
        .collect()
}

impl DpdfNet {
    pub fn new() -> TractResult<Self> {
        let onnx = tract_onnx::onnx();
        let model = onnx.model_for_read(&mut Cursor::new(MODEL))?;
        let state_size: usize = metadata(&model, "state_size")?.parse()?;
        let erb_size: usize = metadata(&model, "erb_norm_state_size")?.parse()?;
        let spec_size: usize = metadata(&model, "spec_norm_state_size")?.parse()?;
        let erb_init = floats(&metadata(&model, "erb_norm_init")?)?;
        let spec_init = floats(&metadata(&model, "spec_norm_init")?)?;
        if metadata(&model, "sample_rate")? != "48000"
            || metadata(&model, "n_fft")? != WIN.to_string()
            || metadata(&model, "hop_length")? != HOP.to_string()
            || erb_init.len() != erb_size
            || spec_init.len() != spec_size
            || erb_size + spec_size > state_size
        {
            bail!("unexpected DPDFNet model");
        }
        let mut init = vec![0f32; state_size];
        init[..erb_size].copy_from_slice(&erb_init);
        init[erb_size..erb_size + spec_size].copy_from_slice(&spec_init);
        let init_state = tract_ndarray::Array1::from(init).into_tensor();

        let model = model
            .with_input_fact(0, f32::fact([1, 1, BINS, 2]).into())?
            .with_input_fact(1, f32::fact([state_size]).into())?
            .into_optimized()?
            .into_runnable()?;

        let mut planner = RealFftPlanner::<f32>::new();
        let forward = planner.plan_fft_forward(WIN);
        let inverse = planner.plan_fft_inverse(WIN);
        let scratch_fwd = forward.make_scratch_vec();
        let scratch_inv = inverse.make_scratch_vec();
        Ok(Self {
            model,
            state: init_state.clone(),
            init_state,
            window: vorbis_window(WIN),
            forward,
            inverse,
            previous: vec![0.0; HOP],
            time: vec![0.0; WIN],
            spectrum: vec![Complex32::default(); BINS],
            scratch_fwd,
            scratch_inv,
            history: vec![vec![Complex32::default(); BINS]; MODEL_LOOKAHEAD_FRAMES + 1],
            overlap: vec![0.0; WIN],
            mix: 0.0,
        })
    }

    /// Forgets everything heard so far.
    pub fn reset(&mut self) {
        self.state = self.init_state.clone();
        self.previous.fill(0.0);
        self.overlap.fill(0.0);
        for frame in &mut self.history {
            frame.fill(Complex32::default());
        }
    }

    pub fn set_attenuation_limit_db(&mut self, db: f32) {
        let db = db.abs();
        self.mix = if db >= 100.0 {
            0.0
        } else if db < 0.01 {
            1.0
        } else {
            10f32.powf(-db / 20.0)
        };
    }

    /// Cleans one frame of 480 samples in -1..1, in place.
    pub fn process(&mut self, frame: &mut [f32]) -> TractResult<()> {
        if frame.len() != HOP {
            bail!("expected {HOP} samples, got {}", frame.len());
        }
        if frame.iter().all(|s| *s == 0.0) && self.previous.iter().all(|s| *s == 0.0) {
            // Digital silence (a muted device, a flush): nothing to clean,
            // and running the model on it drags its running level estimates
            // far below any real microphone, which took seconds to recover
            // from (PESQ 2.0 instead of 2.7 after 70 ms of silence).
            self.history.rotate_left(1);
            self.history[MODEL_LOOKAHEAD_FRAMES].fill(Complex32::default());
            frame.copy_from_slice(&self.overlap[..HOP]);
            self.overlap.copy_within(HOP.., 0);
            self.overlap[HOP..].fill(0.0);
            return Ok(());
        }
        // Analysis: the previous frame and this one, windowed.
        for i in 0..HOP {
            self.time[i] = self.previous[i] * self.window[i];
            self.time[HOP + i] = frame[i] * self.window[HOP + i];
        }
        self.previous.copy_from_slice(frame);
        self.forward
            .process_with_scratch(&mut self.time, &mut self.spectrum, &mut self.scratch_fwd)
            .map_err(|e| format_err!("{e}"))?;
        // Keep it for the attenuation limit.
        self.history.rotate_left(1);
        self.history[MODEL_LOOKAHEAD_FRAMES].copy_from_slice(&self.spectrum);

        let mut input = Tensor::zero::<f32>(&[1, 1, BINS, 2])?;
        {
            let mut view = input.to_plain_array_view_mut::<f32>()?;
            let values = view.as_slice_mut().ok_or_else(|| format_err!("layout"))?;
            for (bin, c) in self.spectrum.iter().enumerate() {
                values[2 * bin] = c.re;
                values[2 * bin + 1] = c.im;
            }
        }
        let state = std::mem::replace(&mut self.state, Tensor::default());
        let mut outputs = self.model.run(tvec!(input.into(), state.into()))?;
        let state = outputs.pop().ok_or_else(|| format_err!("no state"))?;
        let cleaned = outputs.pop().ok_or_else(|| format_err!("no spectrum"))?;
        self.state = state.into_tensor();
        let cleaned = cleaned.into_tensor();
        let cleaned = cleaned.to_plain_array_view::<f32>()?;
        let cleaned = cleaned.as_slice().ok_or_else(|| format_err!("layout"))?;

        // The model's output lines up with the input from
        // MODEL_LOOKAHEAD_FRAMES frames ago.
        let noisy = &self.history[0];
        let keep = 1.0 - self.mix;
        for (bin, out) in self.spectrum.iter_mut().enumerate() {
            let c = Complex32::new(cleaned[2 * bin], cleaned[2 * bin + 1]);
            *out = c * keep + noisy[bin] * self.mix;
        }
        // realfft wants the DC and Nyquist bins real.
        self.spectrum[0].im = 0.0;
        self.spectrum[BINS - 1].im = 0.0;
        self.inverse
            .process_with_scratch(&mut self.spectrum, &mut self.time, &mut self.scratch_inv)
            .map_err(|e| format_err!("{e}"))?;

        // Synthesis: window, overlap-add, and hand out the finished half.
        let scale = 1.0 / WIN as f32;
        for i in 0..WIN {
            self.overlap[i] += self.time[i] * scale * self.window[i];
        }
        frame.copy_from_slice(&self.overlap[..HOP]);
        self.overlap.copy_within(HOP.., 0);
        self.overlap[HOP..].fill(0.0);
        Ok(())
    }
}
