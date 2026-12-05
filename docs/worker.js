// Whisper'ı tarayıcıda çalıştırır. Ses hiçbir sunucuya gönderilmez;
// yalnızca model dosyaları ilk seferde Hugging Face'ten indirilip önbelleğe alınır.
import { pipeline } from "https://cdn.jsdelivr.net/npm/@huggingface/transformers@4.3.2";

let asr = null;
let loadedKey = null;

async function load({ model, device, dtype }) {
  const key = `${model}|${device}|${JSON.stringify(dtype)}`;
  if (asr && loadedKey === key) return;
  if (asr) await asr.dispose?.();
  asr = null;
  const files = new Map();
  asr = await pipeline("automatic-speech-recognition", model, {
    device,
    dtype,
    progress_callback: (p) => {
      if (p.status !== "progress" || !p.total) return;
      files.set(p.file, { loaded: p.loaded, total: p.total });
      let loaded = 0, total = 0;
      for (const f of files.values()) { loaded += f.loaded; total += f.total; }
      postMessage({ type: "progress", loaded, total });
    },
  });
  loadedKey = key;
}

self.onmessage = async ({ data }) => {
  try {
    if (data.type === "load") {
      await load(data);
      postMessage({ type: "ready" });
    } else if (data.type === "transcribe") {
      const t0 = performance.now();
      const out = await asr(data.audio, {
        language: "turkish",
        task: "transcribe",
        chunk_length_s: 30,
        stride_length_s: 5,
      });
      postMessage({ type: "result", text: out.text.trim(), ms: performance.now() - t0 });
    }
  } catch (e) {
    postMessage({ type: "error", message: String(e?.message || e) });
  }
};
