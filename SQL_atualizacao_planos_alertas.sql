-- VYBE: atualização segura da troca de plano no painel administrativo
-- Execute uma vez no Supabase > SQL Editor.
-- O perfil vybe_usuarios guarda somente um plano atual por usuário.
-- Ao escolher outro plano, o valor anterior é substituído; pagamentos antigos
-- continuam em vybe_pagamentos como histórico financeiro e NÃO são apagados.

CREATE OR REPLACE FUNCTION public.admin_atualizar_usuario_vybe(
  p_usuario_id UUID,
  p_plano TEXT,
  p_ativo BOOLEAN
) RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()
  ) THEN
    RAISE EXCEPTION 'Acesso administrativo não autorizado.';
  END IF;

  IF p_plano NOT IN ('gratuito','universitario','intermediario','premium') THEN
    RAISE EXCEPTION 'Plano inválido.';
  END IF;

  UPDATE public.vybe_usuarios
  SET plano = p_plano,
      ativo = p_ativo,
      inicio_plano = CASE
        WHEN plano IS DISTINCT FROM p_plano THEN NOW()
        ELSE inicio_plano
      END,
      fim_plano = CASE
        WHEN plano IS DISTINCT FROM p_plano THEN
          CASE p_plano
            WHEN 'universitario' THEN NOW() + INTERVAL '1 month'
            WHEN 'intermediario' THEN NOW() + INTERVAL '6 months'
            WHEN 'premium' THEN NOW() + INTERVAL '1 year'
            ELSE NULL
          END
        ELSE fim_plano
      END
  WHERE id = p_usuario_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Usuário não encontrado.';
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_atualizar_usuario_vybe(UUID,TEXT,BOOLEAN) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_atualizar_usuario_vybe(UUID,TEXT,BOOLEAN) TO authenticated;
