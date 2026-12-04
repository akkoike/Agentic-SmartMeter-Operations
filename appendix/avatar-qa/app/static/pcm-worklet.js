// Converts microphone audio (24 kHz, mono) to 100 ms PCM16 chunks for Voice Live.
class Pcm16Processor extends AudioWorkletProcessor {
  constructor() {
    super();
    this.size = 2400;
    this.buffer = new Float32Array(this.size);
    this.offset = 0;
  }

  process(inputs) {
    const channel = inputs[0] && inputs[0][0];
    if (!channel) return true;
    for (let i = 0; i < channel.length; i++) {
      this.buffer[this.offset++] = channel[i];
      if (this.offset === this.size) {
        const pcm = new Int16Array(this.size);
        for (let j = 0; j < this.size; j++) {
          const s = Math.max(-1, Math.min(1, this.buffer[j]));
          pcm[j] = s < 0 ? s * 0x8000 : s * 0x7fff;
        }
        this.port.postMessage(pcm.buffer, [pcm.buffer]);
        this.offset = 0;
      }
    }
    return true;
  }
}

registerProcessor('pcm16-processor', Pcm16Processor);
