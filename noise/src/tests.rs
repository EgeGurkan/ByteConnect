use super::*;

/// A sum of tones that come and go like syllables, with a hiss below it.
fn speech(rate: usize, seconds: usize, hiss: f32) -> (Vec<f32>, Vec<f32>) {
    let mut seed = 7u32;
    let (mut clean, mut noisy) = (Vec::new(), Vec::new());
    for i in 0..rate * seconds {
        let t = i as f32 / rate as f32;
        let syllable = ((t * 3.1 * std::f32::consts::TAU).sin().max(0.0)) * if t % 2.0 < 1.2 { 1.0 } else { 0.0 };
        let base = 140.0 + 20.0 * (t * 2.0).sin();
        let v: f32 = (1..20).map(|h| (t * base * h as f32 * std::f32::consts::TAU).sin() / h as f32).sum();
        let v = v * syllable * 0.12;
        seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
        clean.push(v);
        noisy.push(v + (seed as f32 / u32::MAX as f32 - 0.5) * 2.0 * hiss);
    }
    (clean, noisy)
}

fn power(s: &[f32]) -> f32 {
    s.iter().map(|v| v * v).sum::<f32>() / s.len() as f32
}

fn pause_db(mode: i32, rate: usize) -> (f32, f32, f64) {
    let (_, noisy) = speech(rate, 6, 0.03);
    let mut v = Voice::new(make(mode).unwrap().unwrap(), rate);
    let mut out = noisy.clone();
    let start = Instant::now();
    for piece in out.chunks_mut(rate / 100) {
        v.process(piece).unwrap();
    }
    let took = start.elapsed().as_secs_f64() / 6.0;
    // Between 5.5 and 5.9 seconds nobody speaks, between 4.0 and 5.1 somebody does.
    let part = |a: f32, b: f32| (a * rate as f32) as usize..(b * rate as f32) as usize;
    let db = |r: std::ops::Range<usize>| 10.0 * ((power(&out[r.clone()]) + 1e-12) / power(&noisy[r])).log10();
    (db(part(5.6, 5.9)), db(part(4.0, 5.1)), took)
}

#[test]
fn every_engine_makes_pauses_quiet() {
    for mode in [GATE, RNNOISE, GTCRN, DEEP] {
        for rate in [48000, 16000, 44100] {
            let (pause, voice, took) = pause_db(mode, rate);
            println!("{mode} at {rate}: pause {pause:.1} dB, voice {voice:.1} dB, {:.1} % of the time", took * 100.0);
            assert!(pause < -10.0, "{mode} at {rate} left {pause} dB");
            assert!(pause < voice - 3.0, "{mode} at {rate}: {pause} and {voice}");
        }
    }
}

#[test]
fn another_rate_keeps_a_tone() {
    for (a, b) in [(48000, 16000), (16000, 48000), (44100, 48000), (48000, 44100)] {
        let tone = |rate: usize| (0..rate).map(|i| (i as f32 * 1000.0 * std::f32::consts::TAU / rate as f32).sin()).collect::<Vec<_>>();
        let (mut r, mut out) = (Resampler::new(a, b), Vec::new());
        for piece in tone(a).chunks(a / 100) {
            r.run(piece, &mut out);
        }
        assert!((out.len() as i64 - b as i64).abs() < 60, "{a} to {b}: {}", out.len());
        assert!((power(&out[b / 4..b / 2]) - 0.5).abs() < 0.01);
    }
    // What the lower rate cannot carry is gone, and does not come back as another tone.
    let high: Vec<f32> = (0..48000).map(|i| (i as f32 * 12000.0 * std::f32::consts::TAU / 48000.0).sin()).collect();
    let (mut r, mut out) = (Resampler::new(48000, 16000), Vec::new());
    r.run(&high, &mut out);
    assert!(power(&out[2000..]) < 1e-5);
}

#[test]
fn it_changes_while_somebody_speaks() {
    let (_, noisy) = speech(48000, 1, 0.03);
    let mut sound: Vec<f32> = noisy.iter().map(|v| v * 32768.0).collect();
    process(&mut sound[..480], 48000);
    assert_eq!(sound[100], noisy[100] * 32768.0);
    set(RNNOISE);
    for _ in 0..200 {
        std::thread::sleep(std::time::Duration::from_millis(10));
        process(&mut sound[..480], 48000);
        if works() == RNNOISE {
            break;
        }
    }
    assert_eq!(works(), RNNOISE);
    process(&mut sound[480..640], 16000);
    process(&mut sound[640..800], 16000);
    assert!(sound.iter().all(|v| v.is_finite()));
    set(0);
    std::thread::sleep(std::time::Duration::from_millis(100));

    // Twice as loud, and what stays below the limit is not heard.
    tune(OFF, 200);
    let mut tone = vec![1000.0f32; 480];
    process(&mut tone, 48000);
    assert_eq!(tone[479], 2000.0);
    assert_eq!(level(), -24);
    tune(-20, 100);
    for _ in 0..60 {
        tone.fill(1000.0);
        process(&mut tone, 48000);
    }
    assert_eq!(tone[479], 0.0);
    tone.fill(8000.0);
    process(&mut tone, 48000);
    assert_eq!(tone[479], 8000.0);
    tune(OFF, 100);
}
