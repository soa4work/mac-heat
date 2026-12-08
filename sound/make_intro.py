#!/usr/bin/env python3
"""Монтаж sound/intro.wav из двух записей (см. SOURCES.md). Основа — make_soundtrack.py из прототипа ChatGPT,
сдвинутый под удар на REVEAL. Нарастание — запись 4,73 с, подогнанная под REVEAL почти без растяжения
(atempo = 4.73 / REVEAL; при REVEAL=4.4 это 1.075 — без слышимых артефактов; дальше ~0.8–1.25 лучше не уходить).

Нужны numpy, scipy, ffmpeg:
  python3 sound/make_intro.py <папка с исходными mp3> sound/intro.wav
REVEAL здесь и Intro.climax/stretch в Intro.swift должны совпадать.
"""
import subprocess, sys
from pathlib import Path
import numpy as np
from scipy import signal
from scipy.io import wavfile

RATE = 48000
REVEAL = 4.4                       # главный удар
DURATION = REVEAL + 2.8            # 7,2 с
EPIC = 'breakzstudios-epic-cinematic-reveal-logo-201065.mp3'
TECH = 'hi-tech-reveal-riser-01-by-aberrantrealities-royalty-free-music-639135.mp3'


def decode(path):
    raw = subprocess.check_output(['ffmpeg', '-v', 'error', '-i', str(path), '-ar', str(RATE), '-ac', '2', '-f', 'f32le', '-'])
    return np.frombuffer(raw, dtype=np.float32).reshape(-1, 2).astype(np.float64)


def section(data, a, b):
    return data[round(a * RATE):round(b * RATE)].copy()


def fit(data, seconds):
    """Подогнать длину без изменения высоты (ffmpeg atempo)."""
    tempo = len(data) / RATE / seconds
    raw = subprocess.run(['ffmpeg', '-v', 'error', '-f', 'f32le', '-ar', str(RATE), '-ac', '2', '-i', '-',
                          '-af', f'atempo={tempo:.12f}', '-f', 'f32le', '-'],
                         input=data.astype('<f4').tobytes(), stdout=subprocess.PIPE, check=True).stdout
    out = np.frombuffer(raw, dtype='<f4').reshape(-1, 2).astype(np.float64)
    target = round(seconds * RATE)
    return np.pad(out, ((0, max(0, target - len(out))), (0, 0)))[:target]


def band(data, lo, hi=None):
    sos = signal.butter(2, [lo, hi] if hi else lo, btype='bandpass' if hi else 'highpass', fs=RATE, output='sos')
    return signal.sosfiltfilt(sos, data, axis=0)


def fade(data, fade_in=0.003, fade_out=0.04):
    out = data.copy()
    a, b = min(len(out), round(fade_in * RATE)), min(len(out), round(fade_out * RATE))
    if a: out[:a] *= np.sin(np.linspace(0, np.pi / 2, a))[:, None] ** 2
    if b: out[-b:] *= np.cos(np.linspace(0, np.pi / 2, b))[:, None] ** 2
    return out


def add(mix, data, at, gain=1.0):
    off = round(at * RATE); n = min(len(data), len(mix) - off)
    mix[off:off + n] += data[:n] * gain


src, dest = Path(sys.argv[1]), Path(sys.argv[2])
epic, tech = decode(src / EPIC), decode(src / TECH)
n = round(DURATION * RATE)
mix = np.zeros((n, 2))

# Короткий низкий удар на старте.
start = band(section(tech, 1.832, 2.482), 36, 1800)
st = np.arange(len(start)) / RATE
add(mix, fade(start * np.exp(-st / 0.20)[:, None], 0.003, 0.16), 0.0, 0.53)

# Нарастание: одна цельная запись, громкость растёт; провал 95 мс перед ударом.
pre = fit(section(epic, 0, 4.73), REVEAL)
t = np.arange(len(pre)) / RATE
growth = 0.23 + 0.56 * (t / REVEAL) ** 0.85
dip = 1 - 0.82 * np.clip((t - (REVEAL - 0.095)) / 0.095, 0, 1) ** 1.5
add(mix, fade(band(pre, 32) * growth[:, None] * dip[:, None], 0.006, 0.002), 0.0)

# Удар: продолжение записи + отдельный широкий удар поверх.
body = band(section(epic, 4.73, 7.53), 30)
bt = np.arange(len(body)) / RATE
add(mix, fade(body * np.exp(-np.maximum(bt - 0.26, 0) / 1.27)[:, None], 0.003, 0.28), REVEAL, 0.88)
impact = band(section(tech, 1.832, 4.632), 30, 8000)
it = np.arange(len(impact)) / RATE
add(mix, fade(impact * np.exp(-np.maximum(it - 0.12, 0) / 0.90)[:, None], 0.002, 0.20), REVEAL, 0.48)

# Затухание с REVEAL+1,6 до REVEAL+2,6, дальше тишина.
ft = np.arange(n) / RATE
mix *= np.sin(np.clip((REVEAL + 2.6 - ft) / 1.0, 0, 1) * np.pi / 2)[:, None] ** 2

# Нормировка по true peak (8x) до −1,6 dBTP, без клиппинга.
peak = float(abs(signal.resample_poly(mix, 8, 1, axis=0)).max())
mix *= 10 ** (-1.6 / 20) / max(peak, 1e-12)
wavfile.write(dest, RATE, np.round(np.clip(mix, -1, 1) * 32767).astype('<i2'))
print(f'ok: {DURATION:.1f} с, удар {REVEAL} с, atempo нарастания {4.73 / REVEAL:.3f}')
