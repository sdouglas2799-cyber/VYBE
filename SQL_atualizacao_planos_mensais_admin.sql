-- VYBE | Atualização segura dos planos mensais
-- Faça backup antes. Execute este arquivo uma vez no Supabase > SQL Editor.
-- Não apaga usuários, músicas, solicitações nem histórico de pagamentos.

DO $$
DECLARE r RECORD;
BEGIN
  -- Remove somente CHECK constraints relacionados a plano nas tabelas VYBE,
  -- para permitir a conversão de 'universitario' para 'basic'.
  FOR r IN
    SELECT c.conrelid::regclass AS tabela, c.conname
    FROM pg_constraint c
    JOIN pg_class t ON t.oid = c.conrelid
    JOIN pg_namespace n ON n.oid = t.relnamespace
    WHERE c.contype = 'c' AND n.nspname = 'public'
      AND t.relname IN ('vybe_usuarios','vybe_pagamentos','vybe_solicitacoes')
      AND pg_get_constraintdef(c.oid) ILIKE '%plano%'
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', r.tabela, r.conname);
  END LOOP;
END $$;

UPDATE public.vybe_usuarios SET plano='basic' WHERE plano='universitario';
UPDATE public.vybe_pagamentos SET plano='basic' WHERE plano='universitario';
UPDATE public.vybe_solicitacoes SET plano_atual='basic' WHERE plano_atual='universitario';
UPDATE public.vybe_solicitacoes SET plano_solicitado='basic' WHERE plano_solicitado='universitario';

ALTER TABLE public.vybe_usuarios
  ADD CONSTRAINT vybe_usuarios_plano_check
  CHECK (plano IN ('gratuito','basic','intermediario','premium'));

ALTER TABLE public.vybe_pagamentos
  ADD CONSTRAINT vybe_pagamentos_plano_check
  CHECK (plano IN ('basic','intermediario','premium'));

ALTER TABLE public.vybe_solicitacoes
  ADD CONSTRAINT vybe_solicitacoes_plano_atual_check
  CHECK (plano_atual IN ('gratuito','basic','intermediario','premium')),
  ADD CONSTRAINT vybe_solicitacoes_plano_solicitado_check
  CHECK (plano_solicitado IN ('gratuito','basic','intermediario','premium'));

-- Aplicação manual de plano pelo painel: plano pago vale 1 mês.
CREATE OR REPLACE FUNCTION public.admin_atualizar_usuario_vybe(
  p_usuario_id UUID, p_plano TEXT, p_ativo BOOLEAN
) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()) THEN
    RAISE EXCEPTION 'Acesso administrativo não autorizado.';
  END IF;
  IF p_plano NOT IN ('gratuito','basic','intermediario','premium') THEN
    RAISE EXCEPTION 'Plano inválido.';
  END IF;
  UPDATE public.vybe_usuarios
  SET plano = p_plano,
      ativo = p_ativo,
      inicio_plano = CASE WHEN plano IS DISTINCT FROM p_plano THEN NOW() ELSE inicio_plano END,
      fim_plano = CASE
        WHEN plano IS DISTINCT FROM p_plano AND p_plano = 'gratuito' THEN NULL
        WHEN plano IS DISTINCT FROM p_plano THEN NOW() + INTERVAL '1 month'
        WHEN p_plano = 'gratuito' THEN NULL
        ELSE fim_plano
      END
  WHERE id = p_usuario_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Usuário não encontrado.'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_atualizar_usuario_vybe(UUID,TEXT,BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_atualizar_usuario_vybe(UUID,TEXT,BOOLEAN) TO authenticated;

-- Confirmar pagamento ativa o plano por 1 mês contado da confirmação.
CREATE OR REPLACE FUNCTION public.admin_confirmar_pagamento_vybe(p_pagamento_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_pagamento public.vybe_pagamentos%ROWTYPE;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()) THEN
    RAISE EXCEPTION 'Acesso administrativo não autorizado.';
  END IF;
  SELECT * INTO v_pagamento
  FROM public.vybe_pagamentos WHERE id = p_pagamento_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pagamento não encontrado.'; END IF;
  IF v_pagamento.plano NOT IN ('basic','intermediario','premium') THEN
    RAISE EXCEPTION 'Plano do pagamento inválido.';
  END IF;
  UPDATE public.vybe_pagamentos
  SET status='pago', pago_em=NOW()
  WHERE id=p_pagamento_id;
  UPDATE public.vybe_usuarios
  SET plano=v_pagamento.plano, ativo=TRUE,
      inicio_plano=NOW(), fim_plano=NOW() + INTERVAL '1 month'
  WHERE id=v_pagamento.usuario_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Perfil do usuário não encontrado.'; END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_confirmar_pagamento_vybe(BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_confirmar_pagamento_vybe(BIGINT) TO authenticated;

-- Aprovação de solicitação também respeita o ciclo mensal.
CREATE OR REPLACE FUNCTION public.resolver_solicitacao_vybe(
  p_solicitacao_id BIGINT, p_aprovar BOOLEAN
) RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_solicitacao public.vybe_solicitacoes%ROWTYPE;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()) THEN
    RAISE EXCEPTION 'Acesso administrativo não autorizado.';
  END IF;
  SELECT * INTO v_solicitacao
  FROM public.vybe_solicitacoes
  WHERE id=p_solicitacao_id AND status='pendente'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Solicitação não encontrada ou já analisada.'; END IF;

  IF p_aprovar THEN
    UPDATE public.vybe_usuarios
    SET plano=v_solicitacao.plano_solicitado,
        ativo=TRUE, inicio_plano=NOW(),
        fim_plano=CASE WHEN v_solicitacao.plano_solicitado='gratuito'
                       THEN NULL ELSE NOW() + INTERVAL '1 month' END
    WHERE id=v_solicitacao.usuario_id;
    UPDATE public.vybe_solicitacoes
    SET status='aprovada', analisado_em=NOW()
    WHERE id=p_solicitacao_id;
  ELSE
    UPDATE public.vybe_solicitacoes
    SET status='recusada', analisado_em=NOW()
    WHERE id=p_solicitacao_id;
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.resolver_solicitacao_vybe(BIGINT,BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolver_solicitacao_vybe(BIGINT,BOOLEAN) TO authenticated;

-- Excluir somente pagamentos pendentes, vencidos ou cancelados.
-- Pagamentos confirmados são preservados como histórico financeiro.
CREATE OR REPLACE FUNCTION public.admin_excluir_pagamento_vybe(p_pagamento_id BIGINT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_status TEXT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()) THEN
    RAISE EXCEPTION 'Acesso administrativo não autorizado.';
  END IF;
  SELECT status INTO v_status
  FROM public.vybe_pagamentos
  WHERE id=p_pagamento_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pagamento não encontrado.'; END IF;
  IF v_status='pago' THEN
    RAISE EXCEPTION 'Pagamentos confirmados não podem ser excluídos; preserve o histórico.';
  END IF;
  DELETE FROM public.vybe_pagamentos WHERE id=p_pagamento_id;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_excluir_pagamento_vybe(BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_excluir_pagamento_vybe(BIGINT) TO authenticated;
