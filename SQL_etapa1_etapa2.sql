-- VYBE | Etapa 1 e 2: playlists sincronizadas, teste gratuito e novos preços
-- Faça backup antes. Execute uma única vez no Supabase > SQL Editor.

-- 1) Playlists vinculadas à conta (não ao aparelho).
CREATE TABLE IF NOT EXISTS public.vybe_playlists (
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  playlist_id TEXT NOT NULL,
  nome TEXT NOT NULL,
  track_ids JSONB NOT NULL DEFAULT '[]'::jsonb,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (user_id, playlist_id)
);
ALTER TABLE public.vybe_playlists ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS vybe_playlists_select_own ON public.vybe_playlists;
DROP POLICY IF EXISTS vybe_playlists_insert_own ON public.vybe_playlists;
DROP POLICY IF EXISTS vybe_playlists_update_own ON public.vybe_playlists;
DROP POLICY IF EXISTS vybe_playlists_delete_own ON public.vybe_playlists;
CREATE POLICY vybe_playlists_select_own ON public.vybe_playlists
  FOR SELECT TO authenticated USING (auth.uid() = user_id);
CREATE POLICY vybe_playlists_insert_own ON public.vybe_playlists
  FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
CREATE POLICY vybe_playlists_update_own ON public.vybe_playlists
  FOR UPDATE TO authenticated USING (auth.uid() = user_id) WITH CHECK (auth.uid() = user_id);
CREATE POLICY vybe_playlists_delete_own ON public.vybe_playlists
  FOR DELETE TO authenticated USING (auth.uid() = user_id);
GRANT SELECT, INSERT, UPDATE, DELETE ON public.vybe_playlists TO authenticated;

-- 2) Um mês de teste para contas gratuitas.
-- O perfil existente usa inicio_plano/fim_plano; não é necessário criar outra tabela.
CREATE OR REPLACE FUNCTION public.vybe_iniciar_teste_gratuito()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.plano = 'gratuito' THEN
    NEW.inicio_plano := COALESCE(NEW.inicio_plano, NOW());
    NEW.fim_plano := COALESCE(NEW.fim_plano, NEW.inicio_plano + INTERVAL '1 month');
    NEW.ativo := TRUE;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS vybe_iniciar_teste_gratuito_trigger ON public.vybe_usuarios;
CREATE TRIGGER vybe_iniciar_teste_gratuito_trigger
BEFORE INSERT ON public.vybe_usuarios
FOR EACH ROW EXECUTE FUNCTION public.vybe_iniciar_teste_gratuito();

-- Contas gratuitas antigas sem vencimento recebem 1 mês a partir desta migração.
UPDATE public.vybe_usuarios
SET inicio_plano = COALESCE(inicio_plano, NOW()),
    fim_plano = COALESCE(fim_plano, COALESCE(inicio_plano, NOW()) + INTERVAL '1 month'),
    ativo = TRUE
WHERE plano = 'gratuito' AND fim_plano IS NULL;

-- 3) A validação individual bloqueia o gratuito depois de 1 mês e respeita a validade paga.
-- Mantém a RPC verificar_vybe existente, usada pelo administrador para ligar/desligar o serviço.
CREATE OR REPLACE FUNCTION public.verificar_acesso_usuario_vybe()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v public.vybe_usuarios%ROWTYPE;
BEGIN
  IF EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()) THEN
    RETURN TRUE;
  END IF;
  SELECT * INTO v FROM public.vybe_usuarios WHERE id = auth.uid();
  IF NOT FOUND OR NOT COALESCE(v.ativo, FALSE) THEN
    RETURN FALSE;
  END IF;
  IF v.plano = 'gratuito' THEN
    RETURN v.fim_plano IS NOT NULL AND v.fim_plano > NOW();
  END IF;
  RETURN v.plano IN ('basic','intermediario','premium')
     AND v.fim_plano IS NOT NULL AND v.fim_plano > NOW();
END;
$$;
REVOKE ALL ON FUNCTION public.verificar_acesso_usuario_vybe() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.verificar_acesso_usuario_vybe() TO anon, authenticated;

-- 4) Troca manual no painel: gratuito = 1 mês; planos pagos = 1 mês.
CREATE OR REPLACE FUNCTION public.admin_atualizar_usuario_vybe(
  p_usuario_id UUID, p_plano TEXT, p_ativo BOOLEAN
) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()) THEN
    RAISE EXCEPTION 'Acesso administrativo não autorizado.';
  END IF;
  IF p_plano NOT IN ('gratuito','basic','intermediario','premium') THEN
    RAISE EXCEPTION 'Plano inválido.';
  END IF;
  UPDATE public.vybe_usuarios
  SET plano = p_plano, ativo = p_ativo,
      inicio_plano = CASE WHEN plano IS DISTINCT FROM p_plano THEN NOW() ELSE inicio_plano END,
      fim_plano = CASE WHEN plano IS DISTINCT FROM p_plano OR p_plano='gratuito'
        THEN NOW() + CASE WHEN p_plano='gratuito' THEN INTERVAL '1 month' ELSE INTERVAL '1 month' END
        ELSE fim_plano END
  WHERE id = p_usuario_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Usuário não encontrado.'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_atualizar_usuario_vybe(UUID,TEXT,BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_atualizar_usuario_vybe(UUID,TEXT,BOOLEAN) TO authenticated;

-- 5) Pagamento confirmado ativa plano pago por um mês a partir da confirmação.
CREATE OR REPLACE FUNCTION public.admin_confirmar_pagamento_vybe(p_pagamento_id BIGINT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_pagamento public.vybe_pagamentos%ROWTYPE;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()) THEN
    RAISE EXCEPTION 'Acesso administrativo não autorizado.';
  END IF;
  SELECT * INTO v_pagamento FROM public.vybe_pagamentos WHERE id = p_pagamento_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pagamento não encontrado.'; END IF;
  IF v_pagamento.plano NOT IN ('basic','intermediario','premium') THEN
    RAISE EXCEPTION 'Plano do pagamento inválido.';
  END IF;
  UPDATE public.vybe_pagamentos SET status='pago', pago_em=NOW() WHERE id=p_pagamento_id;
  UPDATE public.vybe_usuarios
  SET plano=v_pagamento.plano, ativo=TRUE, inicio_plano=NOW(), fim_plano=NOW() + INTERVAL '1 month'
  WHERE id=v_pagamento.usuario_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Perfil do usuário não encontrado.'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_confirmar_pagamento_vybe(BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_confirmar_pagamento_vybe(BIGINT) TO authenticated;

-- 6) Mantém o prazo mensal ao aprovar uma solicitação pelo painel.
CREATE OR REPLACE FUNCTION public.resolver_solicitacao_vybe(
  p_solicitacao_id BIGINT, p_aprovar BOOLEAN
) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_solicitacao public.vybe_solicitacoes%ROWTYPE;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()) THEN
    RAISE EXCEPTION 'Acesso administrativo não autorizado.';
  END IF;
  SELECT * INTO v_solicitacao FROM public.vybe_solicitacoes
  WHERE id=p_solicitacao_id AND status='pendente' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Solicitação não encontrada ou já analisada.'; END IF;
  IF p_aprovar THEN
    UPDATE public.vybe_usuarios
    SET plano=v_solicitacao.plano_solicitado, ativo=TRUE, inicio_plano=NOW(),
        fim_plano=CASE WHEN v_solicitacao.plano_solicitado='gratuito'
          THEN NOW()+INTERVAL '1 month' ELSE NOW()+INTERVAL '1 month' END
    WHERE id=v_solicitacao.usuario_id;
    UPDATE public.vybe_solicitacoes SET status='aprovada', analisado_em=NOW() WHERE id=p_solicitacao_id;
  ELSE
    UPDATE public.vybe_solicitacoes SET status='recusada', analisado_em=NOW() WHERE id=p_solicitacao_id;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.resolver_solicitacao_vybe(BIGINT,BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolver_solicitacao_vybe(BIGINT,BOOLEAN) TO authenticated;
