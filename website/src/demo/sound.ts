// The app plays macOS alert sounds. Those can't ship on a website, so the demo makes its own.

export type Sound = 'done' | 'question' | 'unmute';

interface Note {
  hertz: number;
  at: number;
  seconds: number;
}

const NOTES: Record<Sound, Note[]> = {
  done: [{ hertz: 659, at: 0, seconds: 0.09 }, { hertz: 880, at: 0.08, seconds: 0.2 }],
  question: [{ hertz: 740, at: 0, seconds: 0.1 }, { hertz: 740, at: 0.14, seconds: 0.1 }, { hertz: 988, at: 0.28, seconds: 0.18 }],
  unmute: [{ hertz: 784, at: 0, seconds: 0.12 }],
};

const VOLUME = 0.05;
const ATTACK_SECONDS = 0.008;

let audio: AudioContext | undefined;

export function playSound(sound: Sound): void {
  audio ??= new AudioContext();
  const { currentTime, destination } = audio;
  for (const { hertz, at, seconds } of NOTES[sound]) {
    const start = currentTime + at;
    const oscillator = new OscillatorNode(audio, { type: 'triangle', frequency: hertz });
    const envelope = new GainNode(audio, { gain: 0 });
    envelope.gain.setValueAtTime(0, start);
    envelope.gain.linearRampToValueAtTime(VOLUME, start + ATTACK_SECONDS);
    envelope.gain.exponentialRampToValueAtTime(0.0001, start + seconds);
    oscillator.connect(envelope).connect(destination);
    oscillator.start(start);
    oscillator.stop(start + seconds);
  }
}
