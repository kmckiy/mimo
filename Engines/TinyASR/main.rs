// SPDX-License-Identifier: GPL-3.0-or-later
//! Offline, one dictation per process. No audio or recognized text is saved.
#![forbid(unsafe_code)]

use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::{env, fs, thread};
use tinyasr::{DEFAULT_BEAM, Files, Models, SAMPLE_RATE, Transcription};

const USAGE: &str = "usage: mimo-tiny <model-directory> <auto|ru|en|uk>";

fn load_models(directory: &Path) -> Result<Models, String> {
    let read = |filename: &str| {
        fs::read(directory.join(filename)).map_err(|e| format!("cannot read {filename}: {e}"))
    };
    let asr = read("en-ru-uk.tzf")?;
    let vad = read("silero_vad.onnx")?;
    let mut models = Models::load(Files { asr: &asr, vad: &vad })
        .map_err(|e| format!("cannot load TinyASR models: {e}"))?;
    let threads = thread::available_parallelism().map_or(1, |n| n.get().min(4));
    models.set_threads(threads);
    Ok(models)
}

// A pipe can split a sample across two reads. Retain the trailing 1–3 bytes
// and decode each float once rather than buffering a second copy of the input.
fn read_pcm(mut source: impl Read) -> Result<Vec<f32>, String> {
    // Let Silero settle before the first syllable, even when speech begins at
    // sample zero. 320 ms spans both 10 VAD chunks and 8 recognizer frames.
    // The matching tail also lets the model finish a word at a hard cutoff.
    const CONTEXT: usize = SAMPLE_RATE as usize * 320 / 1000;
    let mut data = vec![0.0; CONTEXT];
    let mut buffer = [0_u8; 16 * 1024];
    let mut pending = 0;
    loop {
        let n = match source.read(&mut buffer[pending..]) {
            Ok(0) if pending == 0 => {
                data.resize(data.len() + CONTEXT, 0.0);
                return Ok(data);
            }
            Ok(0) => return Err("truncated Float32 sample at end of input".into()),
            Ok(n) => pending + n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(format!("cannot read audio: {e}")),
        };
        let mut frames = buffer[..n].chunks_exact(4);
        for bytes in &mut frames {
            let value = f32::from_le_bytes([bytes[0], bytes[1], bytes[2], bytes[3]]);
            if !value.is_finite() {
                return Err("audio contains a non-finite Float32 sample".into());
            }
            data.push(value.clamp(-1.0, 1.0));
        }
        pending = frames.remainder().len();
        buffer.copy_within(n - pending..n, 0);
    }
}

fn run() -> Result<(), String> {
    let mut args = env::args_os().skip(1);
    let directory = PathBuf::from(args.next().ok_or(USAGE)?);
    let language = args.next().ok_or(USAGE)?;
    if args.next().is_some() {
        return Err(USAGE.into());
    }
    let languages: &[&str] = match language.to_str() {
        // TinyASR compares all three decoders for each speech segment.
        Some("auto") => &[],
        Some("ru") => &["ru"],
        Some("en") => &["en"],
        Some("uk") => &["uk"],
        _ => return Err(USAGE.into()),
    };

    let samples = read_pcm(io::stdin().lock())?;
    let models = load_models(&directory)?;
    if languages.iter().any(|lang| !models.langs().contains(lang)) {
        return Err("requested language is missing from this TinyASR model".into());
    }
    let transcription = Transcription::new(&models, &samples, languages, DEFAULT_BEAM);
    drop(samples);

    // Silero VAD inside Transcription drops non-speech. Consume the entire
    // iterator: a long recording may include many pauses or decoder windows.
    let mut text = String::new();
    for word in transcription.flatten() {
        if !text.is_empty() && !word.join {
            text.push(' ');
        }
        text.push_str(&word.text);
    }
    io::stdout().lock().write_all(text.trim().as_bytes())
        .map_err(|e| format!("cannot write transcript: {e}"))
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("mimo-tiny: {message}");
            ExitCode::FAILURE
        }
    }
}
