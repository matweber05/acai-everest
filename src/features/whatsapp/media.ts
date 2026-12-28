import { useQuery } from '@tanstack/react-query';
import { supabase } from '@/lib/supabase';
import type { WaMedia } from '@/types/db';

export const MEDIA_BUCKET = 'whatsapp-media';
export const ACCEPT = '.pdf,.jpg,.jpeg,.png,.mp3,.m4a,.aac,.amr,.ogg,.opus,.txt,.doc,.docx,.xls,.xlsx,.ppt,.pptx';

const OFFICE = 'application/vnd.openxmlformats-officedocument.';
// pela extensão: o tipo informado pelo navegador varia entre sistemas (m4a vira audio/x-m4a, por exemplo)
const MIME: Record<string, string> = {
  pdf: 'application/pdf', jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png',
  mp3: 'audio/mpeg', m4a: 'audio/mp4', aac: 'audio/aac', amr: 'audio/amr', ogg: 'audio/ogg', opus: 'audio/ogg',
  txt: 'text/plain', doc: 'application/msword', xls: 'application/vnd.ms-excel', ppt: 'application/vnd.ms-powerpoint',
  docx: `${OFFICE}wordprocessingml.document`, xlsx: `${OFFICE}spreadsheetml.sheet`, pptx: `${OFFICE}presentationml.presentation`,
};

export const extensionOf = (name: string) => name.split('.').pop()?.toLowerCase() ?? '';
export const mimeOf = (name: string): string | null => MIME[extensionOf(name)] ?? null;

/** Mensagem de erro, ou null quando o WhatsApp aceita o arquivo. */
export function fileProblem(file: { name: string; size: number }): string | null {
  const mime = mimeOf(file.name);
  if (!mime) return 'Este tipo de arquivo não é aceito pelo WhatsApp.';
  if (!file.size) return 'O arquivo está vazio.';
  const max = mime.startsWith('image/') ? 5 : 16;
  return file.size > max * 1024 * 1024 ? `Arquivo grande demais: o limite é ${max} MB.` : null;
}

export const fileSize = (bytes?: number) => (!bytes ? '' : bytes < 1024 * 1024 ? `${Math.max(1, Math.round(bytes / 1024))} KB` : `${(bytes / 1024 / 1024).toFixed(1).replace('.', ',')} MB`);

const PLACEHOLDER: Record<string, string> = { image: '📷 Imagem', audio: '🎤 Áudio', document: '📄 Documento', video: '🎥 Vídeo', sticker: '🖼️ Figurinha', location: '📍 Localização', contacts: '👤 Contato' };
/** Prévia legível na lista: o banco guarda anexos recebidos como "[document]", "[audio]"… */
export const preview = (body: string | null) => (body ?? '')
  .replace(/^\[(\w+)\]$/, (all, type: string) => PLACEHOLDER[type] ?? all)
  .replace(/^\[Documento\] /, '📄 ').replace(/^\[Mensagem de voz\]$/, '🎤 Mensagem de voz').replace(/^\[Imagem\]$/, '📷 Imagem').replace(/^\[Áudio\]$/, '🎤 Áudio');

/** Link temporário: o bucket é privado. */
export function useMediaUrl(media: WaMedia) {
  return useQuery({
    queryKey: ['wa-media', media.path],
    enabled: !!media.path,
    staleTime: 50 * 60_000,
    queryFn: async () => {
      const { data, error } = await supabase.storage.from(MEDIA_BUCKET).createSignedUrl(media.path!, 3600);
      if (error) throw error;
      return data.signedUrl;
    },
  });
}
