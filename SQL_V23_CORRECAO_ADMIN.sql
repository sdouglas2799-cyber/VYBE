-- VYBE V23: executar no SQL Editor do Supabase (apos backup).
-- Requer as tabelas do VYBE ja existentes. Nao apaga dados na instalacao.
BEGIN;
CREATE OR REPLACE FUNCTION public.admin_renomear_pasta_vybe(p_antigo text, p_novo text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.vybe_admins WHERE id=auth.uid()) THEN RAISE EXCEPTION 'Acesso administrativo nao autorizado'; END IF;
 IF p_antigo IS NULL OR p_novo IS NULL OR btrim(p_novo)='' OR btrim(p_antigo)='' THEN RAISE EXCEPTION 'Nome de pasta invalido'; END IF;
 IF btrim(p_antigo)=btrim(p_novo) THEN RETURN; END IF;
 IF EXISTS (SELECT 1 FROM public.vybe_musicas WHERE album_nome=btrim(p_novo)) THEN RAISE EXCEPTION 'Ja existe uma pasta com esse nome'; END IF;
 UPDATE public.vybe_musicas SET album_nome=btrim(p_novo) WHERE album_nome=p_antigo;
 IF NOT FOUND THEN RAISE EXCEPTION 'Pasta nao encontrada'; END IF;
END; $$;
CREATE OR REPLACE FUNCTION public.admin_apagar_mensagem_vybe(p_id bigint)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.vybe_admins WHERE id=auth.uid()) THEN RAISE EXCEPTION 'Acesso administrativo nao autorizado'; END IF;
 DELETE FROM public.vybe_mensagens WHERE id=p_id AND status='respondida';
 IF NOT FOUND THEN RAISE EXCEPTION 'Mensagem inexistente ou ainda nao marcada como respondida'; END IF;
END; $$;
CREATE OR REPLACE FUNCTION public.admin_apagar_pagamento_vybe(p_id bigint)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.vybe_admins WHERE id=auth.uid()) THEN RAISE EXCEPTION 'Acesso administrativo nao autorizado'; END IF;
 DELETE FROM public.vybe_pagamentos WHERE id=p_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Pagamento nao encontrado'; END IF;
END; $$;
REVOKE ALL ON FUNCTION public.admin_renomear_pasta_vybe(text,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_apagar_mensagem_vybe(bigint) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.admin_apagar_pagamento_vybe(bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_renomear_pasta_vybe(text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_apagar_mensagem_vybe(bigint) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_apagar_pagamento_vybe(bigint) TO authenticated;
-- Permissoes para exclusao de musicas e arquivos pela administracao.
ALTER TABLE public.vybe_musicas ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "Admin exclui musicas VYBE" ON public.vybe_musicas;
CREATE POLICY "Admin exclui musicas VYBE" ON public.vybe_musicas FOR DELETE TO authenticated USING (EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id=auth.uid()));
GRANT DELETE ON public.vybe_musicas TO authenticated;
DROP POLICY IF EXISTS "Admin remove arquivos Musicas VYBE" ON storage.objects;
CREATE POLICY "Admin remove arquivos Musicas VYBE" ON storage.objects FOR DELETE TO authenticated USING (bucket_id='Musicas' AND EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id=auth.uid()));
NOTIFY pgrst, 'reload schema';
COMMIT;
