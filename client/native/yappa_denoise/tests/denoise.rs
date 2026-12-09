//! End-to-end checks of the C ABI on synthetic audio: a vowel-like voice in
//! steady broadband noise, in WebRTC's sample scale.

use std::f32::consts::{PI, TAU};
use std::time::Instant;

use yappa_denoise::*;

const SR: f32 = 48_000.0;
const FULL_SCALE: f32 = 32_768.0;

/// A pulse train at 120 Hz through three formant resonators.
fn vowel(len: usize) -> Vec<f32> {
    let formants = [(700.0, 80.0), (1220.0, 90.0), (2600.0, 120.0)];
    let mut states = [[0f32; 2]; 3];
    (0..len)
        .map(|i| {
            let pulse = if i % 400 == 0 { 1.0 } else { 0.0 };
            let mut y = 0.0;
            for (&(freq, bandwidth), s) in formants.iter().zip(states.iter_mut()) {
                let r = (-PI * bandwidth / SR).exp();
                let out = pulse + 2.0 * r * (TAU * freq / SR).cos() * s[0] - r * r * s[1];
                s[1] = s[0];
                s[0] = out;
                y += out;
            }
            0.02 * y
        })
        .collect()
}

/// Deterministic white noise in -1..1.
fn noise(len: usize) -> Vec<f32> {
    let mut state = 0x2545_f491_4f6c_dd1d_u64;
    (0..len)
        .map(|_| {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            (state >> 40) as f32 / (1u64 << 23) as f32 - 1.0
        })
        .collect()
}

fn rms(samples: &[f32]) -> f32 {
    (samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32).sqrt()
}

fn db(ratio: f32) -> f32 {
    20.0 * ratio.max(1e-9).log10()
}

fn run(input: &[f32], limit_db: Option<f32>) -> (Vec<f32>, f64) {
    let denoiser = yappa_denoise_create();
    assert!(!denoiser.is_null());
    let frame = unsafe { yappa_denoise_frame_size(denoiser) } as usize;
    assert_eq!(frame, 480);
    if let Some(limit) = limit_db {
        unsafe { yappa_denoise_set_attenuation_limit_db(denoiser, limit) };
    }
    let mut output = input.to_vec();
    let started = Instant::now();
    for chunk in output.chunks_exact_mut(frame) {
        let status =
            unsafe { yappa_denoise_process(denoiser, chunk.as_mut_ptr(), frame as u32, FULL_SCALE) };
        assert_eq!(status, 0);
    }
    let per_frame_ms =
        started.elapsed().as_secs_f64() * 1000.0 / (input.len() / frame) as f64;
    unsafe { yappa_denoise_destroy(denoiser) };
    (output, per_frame_ms)
}

/// Four seconds: noise alone, then voice in noise, then noise alone again.
fn scene() -> (Vec<f32>, Vec<f32>) {
    let len = 4 * SR as usize;
    let voice: Vec<f32> = vowel(len)
        .into_iter()
        .enumerate()
        .map(|(i, s)| {
            let t = i as f32 / SR;
            if (1.5..3.0).contains(&t) {
                // syllables of 250 ms
                s * (0.5 - 0.5 * (TAU * 4.0 * t).cos()).powi(2)
            } else {
                0.0
            }
        })
        .collect();
    let mixed = voice
        .iter()
        .zip(noise(len))
        .map(|(v, n)| (v * 6.0 + n * 0.01) * FULL_SCALE)
        .collect();
    let voice = voice.into_iter().map(|v| v * 6.0 * FULL_SCALE).collect();
    (mixed, voice)
}

#[test]
fn reports_its_shape() {
    assert_eq!(yappa_denoise_abi_version(), ABI_VERSION);
    let denoiser = yappa_denoise_create();
    assert!(!denoiser.is_null());
    assert_eq!(unsafe { yappa_denoise_frame_size(denoiser) }, 480);
    // 30 ms: what Yappa's documentation and settings text promise.
    assert_eq!(unsafe { yappa_denoise_delay_samples(denoiser) }, 1440);
    unsafe { yappa_denoise_destroy(denoiser) };
}

#[test]
fn removes_steady_noise_and_keeps_the_voice() {
    let (mixed, voice) = scene();
    let (output, per_frame_ms) = run(&mixed, None);
    let sr = SR as usize;

    // Noise alone, after the model has settled.
    let noise_in = rms(&mixed[sr / 2..sr]);
    let noise_out = rms(&output[sr / 2..sr]);
    let reduction = db(noise_in / noise_out);
    // Voice, shifted by the model's delay.
    let delay = 1440;
    let voice_in = rms(&voice[3 * sr / 2..3 * sr]);
    let voice_out = rms(&output[3 * sr / 2 + delay..3 * sr + delay]);
    let voice_change = db(voice_out / voice_in);

    eprintln!(
        "noise reduced by {reduction:.1} dB, voice level changed by {voice_change:+.1} dB, \
         {per_frame_ms:.2} ms per 10 ms frame"
    );
    assert!(reduction > 25.0, "noise only reduced by {reduction:.1} dB");
    assert!(voice_change.abs() < 4.0, "voice level changed by {voice_change:.1} dB");
    assert!(output.iter().all(|s| s.is_finite() && s.abs() <= FULL_SCALE));
}

#[test]
fn attenuation_limit_caps_the_reduction() {
    let (mixed, _) = scene();
    let (output, _) = run(&mixed, Some(12.0));
    let sr = SR as usize;
    let reduction = db(rms(&mixed[sr / 2..sr]) / rms(&output[sr / 2..sr]));
    eprintln!("limited reduction: {reduction:.1} dB");
    assert!((9.0..15.0).contains(&reduction), "got {reduction:.1} dB");
}

#[test]
fn rejects_bad_calls_without_crashing() {
    let denoiser = yappa_denoise_create();
    let mut short = [0f32; 100];
    assert_ne!(
        unsafe { yappa_denoise_process(denoiser, short.as_mut_ptr(), 100, FULL_SCALE) },
        0
    );
    let mut frame = [f32::NAN; 480];
    assert_eq!(
        unsafe { yappa_denoise_process(denoiser, frame.as_mut_ptr(), 480, FULL_SCALE) },
        0
    );
    assert!(frame.iter().all(|s| s.is_finite()));
    assert_ne!(
        unsafe { yappa_denoise_process(std::ptr::null_mut(), frame.as_mut_ptr(), 480, 1.0) },
        0
    );
    unsafe { yappa_denoise_destroy(denoiser) };
    unsafe { yappa_denoise_destroy(std::ptr::null_mut()) };
}
