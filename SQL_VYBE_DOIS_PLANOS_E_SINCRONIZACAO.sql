-- VYBE | Migração para dois planos, teste de 30 dias e favoritos sincronizados
-- Faça backup do Supabase antes de executar.
-- Execute este arquivo UMA vez no Supabase > SQL Editor.

-- 1) Favoritos de músicas da nuvem sincronizados por conta (não por aparelho).
CREATE TABLE IF NOT EXISTS public.vybe_favoritas (
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  track_id TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (user_id, track_id)
);
ALTER TABLE public.vybe_favoritas ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS vybe_favoritas_select_own ON public.vybe_favoritas;
DROP POLICY IF EXISTS vybe_favoritas_insert_own ON public.vybe_favoritas;
DROP POLICY IF EXISTS vybe_favoritas_delete_own ON public.vybe_favoritas;
CREATE POLICY vybe_favoritas_select_own ON public.vybe_favoritas
  FOR SELECT TO authenticated USING (auth.uid() = user_id);
CREATE POLICY vybe_favoritas_insert_own ON public.vybe_favoritas
  FOR INSERT TO authenticated WITH CHECK (auth.uid() = user_id);
CREATE POLICY vybe_favoritas_delete_own ON public.vybe_favoritas
  FOR DELETE TO authenticated USING (auth.uid() = user_id);
GRANT SELECT, INSERT, DELETE ON public.vybe_favoritas TO authenticated;

-- 2) Padroniza perfis existentes: somente Gratuito ou Individual.
-- Preserva início, vencimento, status e histórico de pagamentos.
UPDATE public.vybe_usuarios
SET plano = 'basic'
WHERE plano IN ('universitario', 'intermediario', 'premium');

-- Perfis gratuitos antigos sem validade recebem 30 dias a partir do início já registrado.
UPDATE public.vybe_usuarios
SET inicio_plano = COALESCE(inicio_plano, NOW()),
    fim_plano = COALESCE(fim_plano, COALESCE(inicio_plano, NOW()) + INTERVAL '30 days')
WHERE plano = 'gratuito' AND fim_plano IS NULL;

-- 3) Toda nova conta começa com 30 dias gratuitos completos.
CREATE OR REPLACE FUNCTION public.vybe_iniciar_teste_gratuito()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  NEW.plano := 'gratuito';
  NEW.inicio_plano := NOW();
  NEW.fim_plano := NOW() + INTERVAL '30 days';
  NEW.ativo := TRUE;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS vybe_iniciar_teste_gratuito_trigger ON public.vybe_usuarios;
CREATE TRIGGER vybe_iniciar_teste_gratuito_trigger
BEFORE INSERT ON public.vybe_usuarios
FOR EACH ROW EXECUTE FUNCTION public.vybe_iniciar_teste_gratuito();

-- 4) Validação do acesso: Gratuito somente dentro dos 30 dias; Individual enquanto válido.
CREATE OR REPLACE FUNCTION public.verificar_acesso_usuario_vybe()
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v public.vybe_usuarios%ROWTYPE;
BEGIN
  IF EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()) THEN
    RETURN TRUE;
  END IF;
  SELECT * INTO v FROM public.vybe_usuarios WHERE id = auth.uid();
  IF NOT FOUND OR NOT COALESCE(v.ativo, FALSE) THEN RETURN FALSE; END IF;
  IF v.fim_plano IS NULL OR v.fim_plano <= NOW() THEN RETURN FALSE; END IF;
  RETURN v.plano IN ('gratuito','basic');
END;
$$;
REVOKE ALL ON FUNCTION public.verificar_acesso_usuario_vybe() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.verificar_acesso_usuario_vybe() TO anon, authenticated;

-- 5) O administrador pode aplicar somente Gratuito ou Individual.
-- Ambos têm validade de 30 dias; o gratuito é para período de experiência.
CREATE OR REPLACE FUNCTION public.admin_atualizar_usuario_vybe(
  p_usuario_id UUID, p_plano TEXT, p_ativo BOOLEAN
) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_plano TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()) THEN
    RAISE EXCEPTION 'Acesso administrativo não autorizado.';
  END IF;
  IF p_plano NOT IN ('gratuito','basic','universitario','intermediario','premium') THEN
    RAISE EXCEPTION 'Plano inválido.';
  END IF;
  v_plano := CASE WHEN p_plano='gratuito' THEN 'gratuito' ELSE 'basic' END;
  UPDATE public.vybe_usuarios
  SET plano = v_plano, ativo = p_ativo,
      inicio_plano = NOW(), fim_plano = NOW() + INTERVAL '30 days'
  WHERE id = p_usuario_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Usuário não encontrado.'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_atualizar_usuario_vybe(UUID,TEXT,BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_atualizar_usuario_vybe(UUID,TEXT,BOOLEAN) TO authenticated;

-- 6) Pagamento confirmado: valores antigos de plano são aceitos como compatibilidade,
-- mas a conta passa a ter somente o VYBE Individual.
CREATE OR REPLACE FUNCTION public.admin_confirmar_pagamento_vybe(p_pagamento_id BIGINT)
RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_pagamento public.vybe_pagamentos%ROWTYPE;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()) THEN
    RAISE EXCEPTION 'Acesso administrativo não autorizado.';
  END IF;
  SELECT * INTO v_pagamento FROM public.vybe_pagamentos WHERE id = p_pagamento_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pagamento não encontrado.'; END IF;
  IF v_pagamento.plano NOT IN ('basic','universitario','intermediario','premium') THEN
    RAISE EXCEPTION 'Plano do pagamento inválido.';
  END IF;
  UPDATE public.vybe_pagamentos SET status='pago', pago_em=NOW() WHERE id=p_pagamento_id;
  UPDATE public.vybe_usuarios
  SET plano='basic', ativo=TRUE, inicio_plano=NOW(), fim_plano=NOW() + INTERVAL '30 days'
  WHERE id=v_pagamento.usuario_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Perfil do usuário não encontrado.'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_confirmar_pagamento_vybe(BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_confirmar_pagamento_vybe(BIGINT) TO authenticated;

-- 7) Solicitações aprovadas também convergem para os dois planos.
CREATE OR REPLACE FUNCTION public.resolver_solicitacao_vybe(
  p_solicitacao_id BIGINT, p_aprovar BOOLEAN
) RETURNS VOID LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_solicitacao public.vybe_solicitacoes%ROWTYPE; v_plano TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()) THEN
    RAISE EXCEPTION 'Acesso administrativo não autorizado.';
  END IF;
  SELECT * INTO v_solicitacao FROM public.vybe_solicitacoes
  WHERE id=p_solicitacao_id AND status='pendente' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Solicitação não encontrada ou já analisada.'; END IF;
  IF p_aprovar THEN
    IF v_solicitacao.plano_solicitado NOT IN ('gratuito','basic','universitario','intermediario','premium') THEN
      RAISE EXCEPTION 'Plano solicitado inválido.';
    END IF;
    v_plano := CASE WHEN v_solicitacao.plano_solicitado='gratuito' THEN 'gratuito' ELSE 'basic' END;
    UPDATE public.vybe_usuarios
    SET plano=v_plano, ativo=TRUE, inicio_plano=NOW(), fim_plano=NOW()+INTERVAL '30 days'
    WHERE id=v_solicitacao.usuario_id;
    UPDATE public.vybe_solicitacoes SET status='aprovada', analisado_em=NOW() WHERE id=p_solicitacao_id;
  ELSE
    UPDATE public.vybe_solicitacoes SET status='recusada', analisado_em=NOW() WHERE id=p_solicitacao_id;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.resolver_solicitacao_vybe(BIGINT,BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolver_solicitacao_vybe(BIGINT,BOOLEAN) TO authenticated;

-- Observação: a validação do acesso global (verificar_vybe) e as tabelas de pagamentos
-- permanecem como estão. Nenhum histórico de pagamentos é apagado.
