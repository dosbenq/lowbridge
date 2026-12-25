"""Makes the four sounds of Beginner driving (CoachSound in app/Guidance) as WAV files in the app: `python3 sounds.py`. Needs numpy.

Warm wooden notes with most of their energy between 400 Hz and 2 kHz, where a phone speaker is loud and road noise is not. "Get ready"
rises, "slow" falls, "look" is a double knock from the side to check, "on track" is a soft chord. The seed is fixed: every run is the same.
"""

import wave
from pathlib import Path

import numpy as np

OUT = Path(__file__).resolve().parents[2] / "Lowbridge" / "CoachSounds"
SR = 44100
rng = np.random.default_rng(3)


def room(x, wet=0.16, seconds=0.32):
    """A small room around the dry stereo sound."""
    n = int(SR * seconds)
    ir = rng.standard_normal((n, 2)) * np.exp(-np.arange(n) / SR * 16)[:, None]
    ir = np.cumsum(ir, 0) * 0.04 + ir * 0.25
    ir[: int(0.008 * SR)] = 0
    ir /= np.sqrt((ir**2).sum(0))
    size = len(x) + n
    y = np.fft.irfft(np.fft.rfft(x, size, axis=0) * np.fft.rfft(ir, size, axis=0), size, axis=0)
    out = np.zeros((size, 2))
    out[: len(x)] += x
    return out + wet * y


def mallet(f, seconds=0.55, gain=1.0):
    """A wooden bar: the note, its fourth partial and a soft attack."""
    t = np.arange(int(SR * seconds)) / SR
    tone = np.sin(2 * np.pi * f * t) * np.exp(-t / 0.17)
    tone += 0.22 * np.sin(2 * np.pi * 3.93 * f * t) * np.exp(-t / 0.035)
    tone += 0.10 * np.sin(2 * np.pi * 2 * f * t) * np.exp(-t / 0.09)
    return gain * (1 - np.exp(-t / 0.0025)) * tone


def knock(gain=1.0, f=1174.7):
    t = np.arange(int(SR * 0.12)) / SR
    tone = np.sin(2 * np.pi * f * t) * np.exp(-t / 0.022) + 0.35 * np.sin(2 * np.pi * f * 1.51 * t) * np.exp(-t / 0.012)
    return gain * (1 - np.exp(-t / 0.0012)) * tone


def chord_note(f, gain):
    t = np.arange(int(SR * 1.1)) / SR
    return gain * (1 - np.exp(-t / 0.02)) * np.exp(-t / 0.28) * (np.sin(2 * np.pi * f * t) + 0.12 * np.sin(2 * np.pi * 2 * f * t))


def mix(seconds, *notes):
    """`notes`: (sound, start in seconds, pan from -1 left to 1 right). The far ear hears it a little later as well as softer."""
    out = np.zeros((int(SR * seconds), 2))
    for x, at, pan in notes:
        i, late, n = int(at * SR), int(abs(pan) * 0.0006 * SR), len(x)
        left, right = i + (late if pan > 0 else 0), i + (late if pan < 0 else 0)
        out[left : left + n, 0] += x * np.cos((pan + 1) * np.pi / 4)
        out[right : right + n, 1] += x * np.sin((pan + 1) * np.pi / 4)
    return out


def save(name, dry, peak):
    y = room(dry)
    y *= peak / np.abs(y).max()
    y = y[: np.where(np.abs(y).max(1) > 0.0015)[0][-1]]
    fade = int(0.03 * SR)
    y[-fade:] *= np.linspace(1, 0, fade)[:, None]
    with wave.open(str(OUT / f"{name}.wav"), "wb") as w:
        w.setnchannels(2)
        w.setsampwidth(2)
        w.setframerate(SR)
        w.writeframes((y * 32767).astype("<i2").tobytes())


OUT.mkdir(exist_ok=True)
save("ready", mix(1.0, (mallet(659.3), 0, -0.1), (mallet(987.8, gain=0.95), 0.14, 0.1)), 0.42)
save("slow", mix(1.2, (mallet(784.0), 0, 0.1), (mallet(523.3, 0.8, 1.05), 0.17, -0.1)), 0.44)
for side, pan in (("Left", -0.86), ("Right", 0.86), ("Both", 0)):
    save(f"look{side}", mix(0.5, (knock(), 0, pan), (knock(0.85), 0.095, pan)), 0.42)
save("onTrack", mix(1.6, (chord_note(523.3, 0.8), 0, -0.3), (chord_note(784.0, 0.7), 0.05, 0.3), (chord_note(1046.5, 0.45), 0.1, 0)), 0.26)
