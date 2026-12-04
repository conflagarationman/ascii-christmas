"""Writes the Christmas loop the saver plays: "Silent Night" (Franz Gruber,
1818, public domain) on a music box over a soft pad, with a little room
reverb. The tail wraps round, so the loop runs into its start without a seam.

    python3 silent_night.py out.wav
Then encode it: afconvert -f m4af -d aac -b 160000 out.wav Resources/ambient.m4a
"""
import sys, wave
import numpy as np

SR = 44100
E = 0.40  # one eighth note, seconds (6/8, slow)
rng = np.random.default_rng(7)

def hz(m): return 440.0 * 2 ** ((m - 69) / 12)

N = dict(C4=60, D4=62, E4=64, F4=65, G4=67, A4=69, B4=71, C5=72, D5=74, E5=76, F5=77, G5=79)
# (note, eighths); None is a rest
MEL = [("G4",3),("A4",1),("G4",2),("E4",6), ("G4",3),("A4",1),("G4",2),("E4",6),
       ("D5",4),("D5",2),("B4",6), ("C5",4),("C5",2),("G4",6),
       ("A4",4),("A4",2),("C5",3),("B4",1),("A4",2),("G4",3),("A4",1),("G4",2),("E4",6),
       ("A4",4),("A4",2),("C5",3),("B4",1),("A4",2),("G4",3),("A4",1),("G4",2),("E4",6),
       ("D5",4),("D5",2),("F5",3),("D5",1),("B4",2),("C5",6),("E5",6),
       ("C5",3),("G4",1),("E4",2),("G4",3),("F4",1),("D4",2),("C4",12)]
# one chord per bar of 6 eighths
CH = dict(C=[48,55,64], F=[53,60,69], G=[43,55,62,65])
BARS = "C C C C G G C C F F C C F F C C G G C C C G C C".split()

bars_per_pass = len(BARS)
interlude = ["C", "F", "C", "G"]
total_bars = 2 * bars_per_pass + 2 * len(interlude)
LEN = int(total_bars * 6 * E * SR)
L = np.zeros(LEN); R = np.zeros(LEN)

def add(buf, start, sig):
    i = int(start * SR) % LEN
    n = len(sig)
    end = i + n
    if end <= LEN:
        buf[i:end] += sig
    else:
        k = LEN - i
        buf[i:] += sig[:k]
        buf[:n - k] += sig[k:]

def tine(m, vel, dur=4.0):
    t = np.arange(int(dur * SR)) / SR
    f = hz(m)
    s = (np.sin(2*np.pi*f*t) * np.exp(-t/1.4)
         + 0.30*np.sin(2*np.pi*2.0*f*t) * np.exp(-t/0.6)
         + 0.10*np.sin(2*np.pi*3.9*f*t) * np.exp(-t/0.25)
         + 0.05*np.sin(2*np.pi*5.4*f*t) * np.exp(-t/0.12))
    s *= np.minimum(t / 0.003, 1)
    return s * vel

def pad(ms, dur):
    t = np.arange(int((dur + 1.5) * SR)) / SR
    env = np.minimum(t / 1.2, 1) * np.clip((dur + 1.5 - t) / 1.5, 0, 1)
    s = np.zeros_like(t)
    for m in ms:
        f = hz(m)
        vib = 1 + 0.002 * np.sin(2*np.pi*4.5*t + rng.uniform(0, 6))
        ph = 2*np.pi*f*np.cumsum(vib)/SR
        s += np.sin(ph) + 0.25*np.sin(2*ph) + 0.08*np.sin(3*ph)
    return s * env / len(ms)

def melody(t0, up, vel, harmony):
    t = t0
    for note, n8 in MEL:
        m = N[note] + up
        pan = rng.uniform(-0.25, 0.25)
        s = tine(m, vel * rng.uniform(0.9, 1.0))
        add(L, t, s * (0.5 - pan * 0.5)); add(R, t, s * (0.5 + pan * 0.5))
        if harmony and n8 >= 3:
            h = tine(m - 4 if note[0] in "EAB" else m - 3, vel * 0.45)
            add(L, t + 0.01, h * 0.6); add(R, t + 0.01, h * 0.4)
        t += n8 * E

def chords(t0, names):
    for k, c in enumerate(names):
        s = pad(CH[c], 6 * E) * 0.12
        add(L, t0 + k * 6 * E, s); add(R, t0 + k * 6 * E, s)

def arpeggio(t0, names):
    for k, c in enumerate(names):
        for j, m in enumerate(CH[c][-3:] + [CH[c][-2] + 12, CH[c][-1] + 12, CH[c][-2] + 12]):
            s = tine(m + 12, 0.28)
            pan = -0.3 + 0.12 * j
            add(L, t0 + (k * 6 + j) * E, s * (0.5 - pan * 0.5)); add(R, t0 + (k * 6 + j) * E, s * (0.5 + pan * 0.5))

bar = 6 * E
t = 0.0
melody(t, 12, 0.55, False); chords(t, BARS); t += bars_per_pass * bar
arpeggio(t, interlude); chords(t, interlude); t += len(interlude) * bar
melody(t, 12, 0.5, True); chords(t, BARS); t += bars_per_pass * bar
arpeggio(t, interlude); chords(t, interlude)

# a small room: a few combs and allpasses, run twice so the tail wraps
def reverb(x):
    out = np.zeros_like(x)
    for d, g in [(1557, .82), (1617, .81), (1491, .83), (1422, .84)]:
        buf = np.concatenate([x, x])
        yb = np.zeros_like(buf)
        # vectorised comb: y[n] = x[n] + g*y[n-d], done block by block
        for s0 in range(0, len(buf), d):
            blk = buf[s0:s0 + d].copy()
            if s0 >= d:
                blk += g * yb[s0 - d:s0 - d + len(blk)]
            yb[s0:s0 + len(blk)] = blk
        out += yb[len(x):]
    for d, g in [(225, .5), (556, .5)]:
        y = np.zeros_like(out)
        for s0 in range(0, len(out), d):
            blk = out[s0:s0 + d]
            prev_y = y[s0 - d:s0 - d + len(blk)] if s0 >= d else 0
            prev_x = out[s0 - d:s0 - d + len(blk)] if s0 >= d else 0
            y[s0:s0 + len(blk)] = -g * blk + prev_x + g * prev_y
        out = y
    return out / 4

wetL, wetR = reverb(L), reverb(np.roll(R, 37))
outL = L + 0.35 * wetL; outR = R + 0.35 * wetR
peak = max(np.abs(outL).max(), np.abs(outR).max())
outL *= 0.5 / peak; outR *= 0.5 / peak
pcm = (np.stack([outL, outR], 1) * 32767).astype(np.int16)
with wave.open(sys.argv[1], "wb") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes(pcm.tobytes())
print(f"{LEN / SR:.1f} s")
