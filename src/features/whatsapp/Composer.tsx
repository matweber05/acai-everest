import { useEffect, useRef, useState, type ClipboardEvent } from 'react';
import { FileText, Loader2, Mic, Paperclip, Send, Smile, Trash2, X } from 'lucide-react';
import { toast } from 'sonner';
import { errorMessage } from '@/lib/errors';
import { supabase } from '@/lib/supabase';
import { ACCEPT, extensionOf, fileProblem, fileSize, MEDIA_BUCKET, mimeOf } from './media';
import { startRecording, type Recording } from './recorder';

const EMOJIS = '😀 😁 😂 🙂 😉 😊 😍 🤩 😎 🤔 😅 🙏 👍 👎 👏 🙌 🤝 💪 👋 ✅ ❌ ⚠️ 🔥 ⭐ 🎉 💜 🍇 🍓 🍌 🥥 🍫 🍨 📦 🚚 💰 🧾 📄 📞 📍 ⏰'.split(' ');
const icon = 'grid h-10 w-10 shrink-0 place-items-center rounded-full text-[#54656f] hover:bg-black/5 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-acai-400 disabled:opacity-50';
const clock = (s: number) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;

export interface MediaToSend { p_path: string; p_mime: string; p_name: string; p_size: number; p_voice: boolean; p_caption: string | null; p_request_id: string }

/** Barra de escrita: texto, emojis, anexo com legenda e mensagem de voz. */
export function Composer({ folder, file, onFile, onText, onMedia }: {
  folder: string; file: File | null; onFile: (f: File | null) => void;
  onText: (text: string) => Promise<void>; onMedia: (m: MediaToSend) => Promise<void>;
}) {
  const [text, setText] = useState('');
  const [emojis, setEmojis] = useState(false);
  const [busy, setBusy] = useState(false);
  const [seconds, setSeconds] = useState<number | null>(null);
  const [preview, setPreview] = useState<string | null>(null);
  const recording = useRef<Recording | null>(null);
  const picker = useRef<HTMLInputElement>(null);
  const area = useRef<HTMLTextAreaElement>(null);

  useEffect(() => {
    if (!file || !mimeOf(file.name)?.startsWith('image/')) { setPreview(null); return; }
    const url = URL.createObjectURL(file);
    setPreview(url);
    return () => URL.revokeObjectURL(url);
  }, [file]);
  useEffect(() => {
    if (seconds === null) return;
    const t = setTimeout(() => setSeconds(seconds + 1), 1000);
    return () => clearTimeout(t);
  }, [seconds]);
  // saiu da conversa no meio da gravação: solta o microfone
  useEffect(() => () => recording.current?.cancel(), []);
  useEffect(() => {
    const el = area.current;
    if (!el) return;
    el.style.height = 'auto';
    el.style.height = `${Math.min(el.scrollHeight, 128)}px`;
  }, [text, seconds]);

  const pick = (f: File | undefined | null) => {
    if (!f) return;
    const problem = fileProblem(f);
    if (problem) toast.error(problem); else onFile(f);
  };

  const upload = async (f: File, voice: boolean, caption: string) => {
    const problem = fileProblem(f);
    if (problem) throw new Error(problem);
    const mime = mimeOf(f.name)!;
    const path = `${folder}/${crypto.randomUUID()}.${extensionOf(f.name)}`;
    const { error } = await supabase.storage.from(MEDIA_BUCKET).upload(path, f, { contentType: mime });
    if (error) throw new Error('Não foi possível subir o arquivo. Tente novamente.');
    await onMedia({ p_path: path, p_mime: mime, p_name: voice ? 'mensagem-de-voz.ogg' : f.name, p_size: f.size, p_voice: voice, p_caption: caption.trim() || null, p_request_id: crypto.randomUUID() });
  };

  const run = async (job: () => Promise<void>) => {
    setBusy(true);
    try { await job(); } catch (e) { toast.error(errorMessage(e)); } finally { setBusy(false); area.current?.focus(); }
  };
  const submit = () => {
    if (busy) return;
    if (file) void run(async () => { await upload(file, false, text); onFile(null); setText(''); });
    else if (text.trim()) void run(async () => { await onText(text); setText(''); setEmojis(false); });
  };
  const record = async () => {
    try {
      recording.current = await startRecording();
      setSeconds(0);
    } catch { toast.error('Não foi possível usar o microfone. Libere o acesso no navegador.'); }
  };
  const finish = (send: boolean) => {
    const rec = recording.current;
    recording.current = null;
    setSeconds(null);
    if (!rec) return;
    if (!send) { rec.cancel(); return; }
    void run(async () => {
      const f = await rec.stop();
      if (f) await upload(f, true, '');
    });
  };
  const paste = (e: ClipboardEvent) => {
    const f = e.clipboardData.files[0];
    if (f) { e.preventDefault(); pick(f); }
  };

  const isAudio = file && mimeOf(file.name)?.startsWith('audio/');
  return (
    <div className="bg-[#f0f2f5]">
      {file && (
        <div className="flex items-center gap-3 border-b border-black/10 px-4 py-3">
          {preview ? <img src={preview} alt="" className="h-20 w-20 rounded-lg object-cover" /> : <FileText className="h-10 w-10 text-[#e5533d]" aria-hidden />}
          <div className="min-w-0 flex-1">
            <p className="truncate text-sm font-medium">{file.name}</p>
            <p className="text-[12px] text-[#667781]">{fileSize(file.size)}{isAudio ? ' · áudio não leva legenda' : ''}</p>
          </div>
          <button type="button" className={icon} onClick={() => onFile(null)} aria-label="Remover anexo"><X className="h-5 w-5" /></button>
        </div>
      )}
      {emojis && seconds === null && (
        <div className="flex max-h-32 flex-wrap gap-1 overflow-y-auto border-b border-black/10 px-3 py-2">
          {EMOJIS.map((e) => <button key={e} type="button" className="h-9 w-9 rounded-lg text-xl hover:bg-black/5" onClick={() => setText((t) => t + e)}>{e}</button>)}
        </div>
      )}
      <div className="flex items-end gap-1.5 px-2.5 py-2">
        {seconds !== null ? (
          <>
            <button type="button" className={icon} onClick={() => finish(false)} aria-label="Cancelar gravação"><Trash2 className="h-5 w-5" /></button>
            <p className="flex h-10 flex-1 items-center justify-end gap-2 text-sm text-[#54656f]" role="status"><span className="h-2.5 w-2.5 animate-pulse rounded-full bg-red-500" />Gravando {clock(seconds)}</p>
            <button type="button" className="grid h-10 w-10 shrink-0 place-items-center rounded-full bg-[#00a884] text-white" onClick={() => finish(true)} aria-label="Enviar mensagem de voz"><Send className="h-5 w-5" /></button>
          </>
        ) : (
          <>
            <button type="button" className={icon} onClick={() => setEmojis((v) => !v)} aria-label="Emojis" aria-pressed={emojis}><Smile className="h-6 w-6" /></button>
            <button type="button" className={icon} onClick={() => picker.current?.click()} aria-label="Anexar PDF, imagem ou áudio" title="Anexar PDF, imagem ou áudio"><Paperclip className="h-6 w-6" /></button>
            <input ref={picker} type="file" accept={ACCEPT} className="hidden" onChange={(e) => { pick(e.target.files?.[0]); e.target.value = ''; }} />
            <textarea ref={area} rows={1} maxLength={1000} value={text} onChange={(e) => setText(e.target.value)} onPaste={paste}
              onKeyDown={(e) => { if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) { e.preventDefault(); submit(); } }}
              aria-label={file ? 'Legenda' : 'Resposta'} placeholder={file ? 'Adicione uma legenda' : 'Digite uma mensagem'} disabled={!!isAudio}
              className="min-h-10 flex-1 resize-none rounded-lg border-0 bg-white px-3 py-2.5 text-[15px] leading-5 placeholder:text-[#667781] focus:outline-none focus:ring-0 disabled:opacity-60" />
            {busy ? <span className={icon} role="status" aria-label="Enviando"><Loader2 className="h-5 w-5 animate-spin" /></span>
              : text.trim() || file ? <button type="button" className={icon} onClick={submit} aria-label="Enviar"><Send className="h-6 w-6" /></button>
              : <button type="button" className={icon} onClick={record} aria-label="Gravar mensagem de voz" title="Gravar mensagem de voz"><Mic className="h-6 w-6" /></button>}
          </>
        )}
      </div>
    </div>
  );
}
