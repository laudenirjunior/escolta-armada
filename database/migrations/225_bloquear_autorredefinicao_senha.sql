-- 225_bloquear_autorredefinicao_senha.sql
-- Pedido de Peçanha em 2026-12-10. Idempotente. APLICADA EM PRODUÇÃO em 2026-12-10 (pelo
-- conector Supabase, migration 225_bloquear_autorredefinicao_senha).
--
-- Causa: a tela Usuários chama public.redefinir_senha_usuario, que aceitava o próprio usuário
-- como alvo (a regra do gestor liberava explicitamente p_usuario_id = auth.uid()). Um gestor
-- redefiniu a própria senha para a provisória por engano, sem informar a senha atual, e
-- perdeu o acesso com a senha que conhecia.
--
-- O que faz:
-- 1. Ninguém redefine a própria senha por esta função: a troca da própria senha é pela tela
--    Trocar senha (supabase.auth.updateUser).
-- 2. Gestor continua sem redefinir a senha de outro gestor (só administrador).
-- O resto da função fica igual à versão da 195 com o lote 2026-10.

CREATE OR REPLACE FUNCTION public.redefinir_senha_usuario(p_usuario_id uuid, p_nova_senha text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'extensions', 'pg_temp'
AS $function$
DECLARE
  v_caller_perfil TEXT;
  v_alvo_perfil   TEXT;
BEGIN
  SELECT p.codigo INTO v_caller_perfil
  FROM public.usuarios u
  INNER JOIN public.dom_perfis p ON p.id = u.perfil_id
  WHERE u.auth_user_id = auth.uid()
    AND u.status = 'ativo';

  IF v_caller_perfil IS NULL OR v_caller_perfil NOT IN ('administrador', 'gestor') THEN
    RAISE EXCEPTION 'Permissão negada. Apenas administradores e gestores podem redefinir senhas.';
  END IF;

  -- 225 (10/12/2026): ninguem redefine a propria senha pela tela de administracao.
  -- A troca da propria senha e pela tela Trocar senha.
  IF p_usuario_id IS NULL OR p_usuario_id = auth.uid() THEN
    RAISE EXCEPTION 'Para trocar a sua própria senha, use a opção Trocar senha.';
  END IF;

  SELECT p.codigo INTO v_alvo_perfil
  FROM public.usuarios u
  INNER JOIN public.dom_perfis p ON p.id = u.perfil_id
  WHERE u.auth_user_id = p_usuario_id;

  IF v_alvo_perfil IS NULL THEN
    RAISE EXCEPTION 'Usuário alvo não encontrado.';
  END IF;

  IF v_alvo_perfil = 'administrador' AND v_caller_perfil <> 'administrador' THEN
    RAISE EXCEPTION 'Permissão negada. Apenas um administrador pode redefinir a senha de outro administrador.';
  END IF;

  IF v_alvo_perfil = 'gestor' AND v_caller_perfil <> 'administrador' THEN
    RAISE EXCEPTION 'Permissão negada. Apenas um administrador pode redefinir a senha de um gestor.';
  END IF;

  IF length(p_nova_senha) < 6 THEN
    RAISE EXCEPTION 'A senha deve ter pelo menos 6 caracteres.';
  END IF;

  UPDATE auth.users
  SET encrypted_password = crypt(p_nova_senha, gen_salt('bf')),
      updated_at = now()
  WHERE id = p_usuario_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Usuário não encontrado na autenticação.';
  END IF;

  UPDATE public.usuarios
  SET troca_senha_obrigatoria = true,
      atualizado_em = now()
  WHERE auth_user_id = p_usuario_id;
END;
$function$;
