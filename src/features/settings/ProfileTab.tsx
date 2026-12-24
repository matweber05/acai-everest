import { useEffect, useState } from 'react';
import { toast } from 'sonner';
import { useAuth } from '@/contexts/AuthContext';
import { supabase } from '@/lib/supabase';
import { errorMessage } from '@/lib/errors';
import { Button } from '@/components/ui/button';
import { Card, CardBody, CardHeader } from '@/components/ui/card';
import { Field, Input } from '@/components/ui/form';

export function ProfileTab() {
  const { profile, session, refresh } = useAuth();
  const [name, setName] = useState(profile?.full_name ?? '');
  const [pwd, setPwd] = useState({ a: '', b: '' });
  const [busy, setBusy] = useState<'name' | 'pwd' | null>(null);
  useEffect(() => { setName(profile?.full_name ?? ''); }, [profile]);

  async function saveName() {
    setBusy('name');
    const { error } = await supabase.from('profiles').update({ full_name: name.trim() }).eq('id', session!.user.id);
    setBusy(null);
    if (error) return toast.error(errorMessage(error));
    await refresh(); toast.success('Nome atualizado');
  }
  async function savePwd() {
    if (pwd.a.length < 8) return toast.error('A senha precisa ter pelo menos 8 caracteres.');
    if (pwd.a !== pwd.b) return toast.error('As senhas não conferem.');
    setBusy('pwd');
    const { error } = await supabase.auth.updateUser({ password: pwd.a });
    setBusy(null);
    if (error) return toast.error(errorMessage(error));
    setPwd({ a: '', b: '' }); toast.success('Senha alterada');
  }

  return (
    <div className="grid gap-5 lg:grid-cols-2">
      <Card>
        <CardHeader title="Meus dados" description={session?.user.email} />
        <CardBody className="space-y-3">
          <Field label="Nome">{(a) => <Input {...a} value={name} onChange={(e) => setName(e.target.value)} />}</Field>
          <div className="flex justify-end"><Button onClick={saveName} loading={busy === 'name'} disabled={name.trim().length < 2}>Salvar</Button></div>
        </CardBody>
      </Card>
      <Card>
        <CardHeader title="Alterar senha" />
        <CardBody className="space-y-3">
          <Field label="Nova senha" hint="Mínimo de 8 caracteres">{(a) => <Input {...a} type="password" autoComplete="new-password" value={pwd.a} onChange={(e) => setPwd({ ...pwd, a: e.target.value })} />}</Field>
          <Field label="Confirmar nova senha">{(a) => <Input {...a} type="password" autoComplete="new-password" value={pwd.b} onChange={(e) => setPwd({ ...pwd, b: e.target.value })} />}</Field>
          <div className="flex justify-end"><Button onClick={savePwd} loading={busy === 'pwd'}>Alterar senha</Button></div>
        </CardBody>
      </Card>
    </div>
  );
}
