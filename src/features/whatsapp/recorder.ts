import encoderPath from 'opus-recorder/dist/encoderWorker.min.js?url';

/** Grava o microfone em OGG/Opus, o formato que o WhatsApp entrega como mensagem de voz. */
export async function startRecording() {
  const { default: Recorder } = await import('opus-recorder');
  // 24 kbps: até uns 2,5 min fica abaixo dos 512 KB em que o WhatsApp mostra o botão de tocar
  const rec = new Recorder({ encoderPath, numberOfChannels: 1, encoderSampleRate: 48000, encoderApplication: 2048, encoderBitRate: 24000, streamPages: false });
  let data: Uint8Array | null = null;
  rec.ondataavailable = (d) => { data = d; };
  await rec.start();
  const end = () => new Promise<void>((resolve) => { rec.onstop = () => { rec.close(); resolve(); }; rec.stop(); });
  return {
    async stop() {
      await end();
      return data ? new File([data as BlobPart], `audio-${Date.now()}.ogg`, { type: 'audio/ogg' }) : null;
    },
    cancel: () => { void end(); },
  };
}
export type Recording = Awaited<ReturnType<typeof startRecording>>;
