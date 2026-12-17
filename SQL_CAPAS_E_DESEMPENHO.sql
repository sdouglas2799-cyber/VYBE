-- VYBE: suporte a capas automáticas de álbuns.
-- Execute no SQL Editor do Supabase antes de publicar esta versão.
-- Não apaga nem altera músicas existentes; a coluna é opcional.
ALTER TABLE public.vybe_musicas
  ADD COLUMN IF NOT EXISTS capa_path TEXT;

-- As capas são salvas no bucket existente "Musicas", na pasta "capas/".
-- O aplicativo solicita URLs temporárias de leitura usando a sessão do usuário.
-- Mantenha as políticas de leitura do bucket alinhadas às políticas já usadas
-- para a biblioteca musical; não torne o bucket público apenas para exibir capas.
