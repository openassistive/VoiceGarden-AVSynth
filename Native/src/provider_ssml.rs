use floravox_ssml::{Prosody, SayAs, Segment};
use rust_tts_wrapper::ssml_expand::expand_word;
use serde::Serialize;
use std::ops::Range;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SpeechRun {
    text: String,
    rate: f32,
    pitch: f32,
    volume: f32,
    pause_after_ms: u32,
    words: Vec<WordMapping>,
}

#[derive(Serialize)]
struct WordMapping {
    spoken: Range<usize>,
    source: Range<usize>,
}

impl SpeechRun {
    fn new(prosody: Prosody) -> Self {
        fn setting(value: Option<f32>) -> f32 {
            value.filter(|value| value.is_finite()).unwrap_or(1.0)
        }
        Self {
            text: String::new(),
            rate: setting(prosody.rate),
            pitch: setting(prosody.pitch),
            volume: setting(prosody.volume),
            pause_after_ms: 0,
            words: Vec::new(),
        }
    }

    fn push_word(&mut self, spoken: &str, source: Range<usize>) {
        if spoken.is_empty() {
            return;
        }
        let start = self.words.last().map_or(0, |word| word.spoken.end + 1);
        if !self.text.is_empty() {
            self.text.push(' ');
        }
        self.text.push_str(spoken);
        let end = start + spoken.encode_utf16().count();
        self.words.push(WordMapping {
            spoken: start..end,
            source,
        });
    }
}

pub fn speech_plan(input: &str) -> Result<Vec<SpeechRun>, String> {
    let document = floravox_ssml::parse(input).map_err(|e| e.to_string())?;
    if input.trim_start().starts_with('<')
        && document
            .warnings
            .iter()
            .any(|w| w.contains("treated as plain text"))
    {
        return Err("macOS supplied malformed speech markup.".into());
    }

    // The parser supplies UTF-8 byte offsets. AVSpeechSynthesisMarker uses
    // NSRange, so both sides of the mapping need UTF-16 offsets.
    let mut offsets = vec![0; input.len() + 1];
    let mut utf16 = 0;
    for (byte, character) in input.char_indices() {
        offsets[byte] = utf16;
        utf16 += character.len_utf16();
    }
    offsets[input.len()] = utf16;

    let mut runs = Vec::<SpeechRun>::new();
    for segment in document.segments {
        match segment {
            Segment::Words { words } => {
                for word in words {
                    let next = SpeechRun::new(word.prosody);
                    if !runs.last().is_some_and(|run| {
                        run.pause_after_ms == 0
                            && run.rate == next.rate
                            && run.pitch == next.pitch
                            && run.volume == next.volume
                    }) {
                        runs.push(next);
                    }
                    let run = runs.last_mut().expect("a speech run was just selected");
                    let source = offsets[word.byte_span.start]..offsets[word.byte_span.end];
                    if word.phonemes.is_none() && !matches!(word.say_as, SayAs::None | SayAs::Other)
                    {
                        for expansion in expand_word(&word.spoken, word.char_span, word.say_as) {
                            run.push_word(&expansion.spoken, source.clone());
                        }
                    } else {
                        run.push_word(&word.spoken, source);
                    }
                }
            }
            Segment::Break { ms, .. } => {
                if runs.is_empty() {
                    runs.push(SpeechRun::new(Prosody::default()));
                }
                let run = runs.last_mut().expect("a speech run was just selected");
                // Keep a malformed or extreme pause from allocating an oversized PCM buffer.
                run.pause_after_ms = run.pause_after_ms.saturating_add(ms).min(60_000);
            }
            _ => {}
        }
    }
    Ok(runs)
}
