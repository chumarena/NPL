//! 1.2 Параллельная медианная фильтрация временного ряда (Rust).
//!
//! Медианный фильтр с окном ширины 2k+1: y[i] = медиана(x[i-k] .. x[i+k]).
//! На краях ряда крайнее значение повторяется (x[-1] = x[0] и т. д.).
//!
//! Ряд делится на T непрерывных фрагментов. Каждый поток получает свой
//! фрагмент вместе с перекрытием (halo) в k элементов слева и справа,
//! чтобы окна на стыках фрагментов были полными. Потоки запускаются через
//! std::thread::scope и пишут в непересекающиеся куски выходного массива,
//! поэтому никакая синхронизация (Mutex и т. п.) не нужна.
//!
//! Запуск:
//!   rustc -O main.rs -o median
//!   ./median gen <n> <доля выбросов> <seed> <k> <out.txt>
//!   ./median file <input.txt> <k> <out.txt>

use std::{env, num::NonZeroUsize};
use std::fs::File;
use std::io::{BufRead, BufReader, BufWriter, Write};
use std::thread;
use std::time::Instant;

/// Генератор псевдослучайных чисел xorshift64* (внешние крейты не используются).
struct Rng(u64);

impl Rng {
    fn new(seed: u64) -> Self {
        Rng(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1)
    }
    fn next_u64(&mut self) -> u64 {
        let mut x = self.0;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        self.0 = x;
        x.wrapping_mul(0x2545_F491_4F6C_DD1D)
    }
    /// Равномерное число из [0, 1).
    fn uniform(&mut self) -> f64 {
        (self.next_u64() >> 11) as f64 / (1u64 << 53) as f64
    }
    /// Нормальное распределение N(0, 1) по методу Бокса - Мюллера.
    fn gauss(&mut self) -> f64 {
        let u1 = self.uniform().max(1e-300);
        let u2 = self.uniform();
        (-2.0 * u1.ln()).sqrt() * (2.0 * std::f64::consts::PI * u2).cos()
    }
}

/// Синтетический ряд: синусоида + гауссов шум + редкие сильные выбросы.
fn generate(n: usize, outlier_fraction: f64, seed: u64) -> Vec<f64> {
    let mut rng = Rng::new(seed);
    (0..n)
        .map(|i| {
            let clean = 10.0 * (2.0 * std::f64::consts::PI * i as f64 / 500.0).sin();
            let mut v = clean + rng.gauss();
            if rng.uniform() < outlier_fraction {
                let sign = if rng.uniform() < 0.5 { -1.0 } else { 1.0 };
                v += sign * (30.0 + 20.0 * rng.uniform());
            }
            v
        })
        .collect()
}

/// Чтение ряда из файла: по одному числу на строку, пустые строки пропускаются.
fn read_series(path: &str) -> Result<Vec<f64>, String> {
    let file = File::open(path).map_err(|e| format!("cannot open {}: {}", path, e))?;
    let mut data = Vec::new();
    for (no, line) in BufReader::new(file).lines().enumerate() {
        let line = line.map_err(|e| format!("read error at line {}: {}", no + 1, e))?;
        let t = line.trim();
        if t.is_empty() {
            continue;
        }
        let v: f64 = t
            .parse()
            .map_err(|_| format!("line {}: '{}' is not a number", no + 1, t))?;
        data.push(v);
    }
    Ok(data)
}

fn write_series(path: &str, y: &[f64]) -> Result<(), String> {
    let file = File::create(path).map_err(|e| format!("cannot create {}: {}", path, e))?;
    let mut w = BufWriter::new(file);
    for v in y {
        writeln!(w, "{:.6}", v).map_err(|e| e.to_string())?;
    }
    w.flush().map_err(|e| e.to_string())
}

/// Медиана окна: копия окна + select_nth_unstable (среднее время O(окна)).
fn median_of(window: &mut [f64]) -> f64 {
    let mid = window.len() / 2;
    let (_, m, _) = window.select_nth_unstable_by(mid, |a, b| a.partial_cmp(b).unwrap());
    *m
}

/// Фильтрация одного фрагмента.
/// `part`  - фрагмент ряда вместе с halo, `part[0]` соответствует индексу `part_start` всего ряда;
/// `start..start+out.len()` - индексы, которые этот поток должен вычислить;
/// `n` - длина всего ряда (нужна, чтобы правильно повторять крайние значения).
fn filter_fragment(part: &[f64], part_start: usize, start: usize, n: usize, k: usize, out: &mut [f64]) {
    let mut window = vec![0.0; 2 * k + 1];
    for (offset, y) in out.iter_mut().enumerate() {
        let i = start + offset;
        for (w, slot) in window.iter_mut().enumerate() {
            // Индекс в исходном ряду с повтором крайних значений.
            let j = (i + w).saturating_sub(k).min(n - 1);
            *slot = part[j - part_start];
        }
        *y = median_of(&mut window);
    }
}

/// Параллельная фильтрация на `threads` потоках.
fn filter_parallel(x: &[f64], k: usize, threads: usize) -> Vec<f64> {
    let n = x.len();
    let mut y = vec![0.0; n];
    let threads = threads.min(n);
    thread::scope(|s| {
        let mut remaining = y.as_mut_slice();
        let mut start = 0;
        for t in 0..threads {
            let width = n / threads + usize::from(t < n % threads);
            let (out, rest) = std::mem::take(&mut remaining).split_at_mut(width);
            remaining = rest;
            let end = start + width;
            // Фрагмент с перекрытием k слева и справа (обрезанный по краям ряда).
            let lo = start.saturating_sub(k);
            let hi = (end + k).min(n);
            let part = &x[lo..hi];
            s.spawn(move || filter_fragment(part, lo, start, n, k, out));
            start = end;
        }
    });
    y
}

/// Обычная последовательная реализация - эталон для проверки.
fn filter_sequential(x: &[f64], k: usize) -> Vec<f64> {
    let n = x.len() as isize;
    let mut window = Vec::with_capacity(2 * k + 1);
    (0..n)
        .map(|i| {
            window.clear();
            for j in (i - k as isize)..=(i + k as isize) {
                window.push(x[j.clamp(0, n - 1) as usize]);
            }
            median_of(&mut window)
        })
        .collect()
}

fn parse<T: std::str::FromStr>(s: &str, what: &str) -> Result<T, String> {
    s.parse().map_err(|_| format!("{} must be a number, got '{}'", what, s))
}

fn run() -> Result<(), String> {
    let args: Vec<String> = env::args().collect();
    let (x, k, out_path, selected) = match args.get(1).map(String::as_str) {
        Some("gen") if matches!(args.len(), 7 | 8) => {
            let n: usize = parse(&args[2], "n")?;
            let frac: f64 = parse(&args[3], "outlier fraction")?;
            let seed: u64 = parse(&args[4], "seed")?;
            let k: i64 = parse(&args[5], "k")?;
            if !(0.0..=1.0).contains(&frac) {
                return Err("outlier fraction must be in [0, 1]".into());
            }
            let selected = args.get(7).map(|s| parse::<NonZeroUsize>(s, "T (positive thread count)")).transpose()?;
            (generate(n, frac, seed), k, args[6].clone(), selected)
        }
        Some("file") if matches!(args.len(), 5 | 6) => {
            let k: i64 = parse(&args[3], "k")?;
            let selected = args.get(5).map(|s| parse::<NonZeroUsize>(s, "T (positive thread count)")).transpose()?;
            (read_series(&args[2])?, k, args[4].clone(), selected)
        }
        _ => {
            return Err("usage:\n  median gen <n> <outlier_fraction> <seed> <k> <out.txt> [T]\n  \
                        median file <input.txt> <k> <out.txt> [T]"
                .into())
        }
    };
    if k < 0 {
        return Err(format!("k must be non-negative, got {}", k));
    }
    let k = k as usize;
    if x.is_empty() {
        return Err("the series is empty".into());
    }
    if k > (x.len() - 1) / 2 {
        return Err(format!("window 2k+1 for k = {} is longer than the series ({} values)", k, x.len()));
    }

    if let Some(t) = selected {
        if t.get() > x.len() {
            return Err(format!("T = {} exceeds the series length ({})", t, x.len()));
        }
    }
    let selected = selected.map_or(8, NonZeroUsize::get);

    println!("Series length: {}, window: {} (k = {})", x.len(), 2 * k + 1, k);
    println!("Available CPU cores: {}", thread::available_parallelism().map(|n| n.get()).unwrap_or(1));

    let t0 = Instant::now();
    let reference = filter_sequential(&x, k);
    println!("Sequential version: {:.1} ms\n", t0.elapsed().as_secs_f64() * 1000.0);

    println!("{:<8} {:<12} {:<9} {}", "threads", "time, ms", "speedup", "check");
    let mut base = 0.0;
    let mut result = Vec::new();
    let mut benchmark = vec![1usize, 2, 4, 8, selected];
    benchmark.sort_unstable();
    benchmark.dedup();
    for threads in benchmark {
        let t = Instant::now();
        let y = filter_parallel(&x, k, threads);
        let ms = t.elapsed().as_secs_f64() * 1000.0;
        if threads == 1 {
            base = ms;
        }
        // Значения должны совпасть с эталоном поэлементно и точно.
        let ok = y.iter().zip(&reference).all(|(a, b)| a.to_bits() == b.to_bits());
        println!("{:<8} {:<12.1} {:<9.2} {}", threads, ms, base / ms, if ok { "OK" } else { "MISMATCH" });
        if threads == selected {
            result = y;
        }
    }

    // Статистика: сколько значений фильтр изменил и сколько из них - сильные поправки (выбросы).
    let diffs: Vec<f64> = x.iter().zip(&result).map(|(a, b)| (a - b).abs()).collect();
    let changed = diffs.iter().filter(|d| **d > 0.0).count();
    // Типичная поправка - медиана ненулевых |x - y|; выброс - поправка в 5 раз больше типичной.
    let mut nonzero: Vec<f64> = diffs.iter().copied().filter(|d| *d > 0.0).collect();
    let typical = if nonzero.is_empty() { 0.0 } else { median_of(&mut nonzero) };
    let suppressed = diffs.iter().filter(|d| **d > 0.0 && **d > 5.0 * typical).count();
    println!("\nValues changed by the filter: {}", changed);
    println!("Suppressed outliers (|x - y| > 5 * typical correction {:.3}): {}", typical, suppressed);

    write_series(&out_path, &result)?;
    println!("Filtered series written to {}", out_path);
    Ok(())
}

fn main() {
    if let Err(e) = run() {
        eprintln!("Error: {}", e);
        std::process::exit(1);
    }
}
