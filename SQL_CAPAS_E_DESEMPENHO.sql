-- VYBE: suporte a capas automáticas de álbuns e correção do erro 403 no upload.
-- Execute este arquivo no SQL Editor do Supabase usando uma conta proprietária do projeto.
-- Não apaga músicas nem arquivos existentes.

ALTER TABLE public.vybe_musicas
  ADD COLUMN IF NOT EXISTS capa_path TEXT;

-- Autoriza SOMENTE a conta administrativa do VYBE a inserir imagens no bucket Musicas.
-- O bucket permanece privado. A política não libera uploads para usuários comuns.
DROP POLICY IF EXISTS "Admin envia capas Musicas VYBE" ON storage.objects;
CREATE POLICY "Admin envia capas Musicas VYBE"
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'Musicas'
  AND auth.uid() = '58d327b0-155b-4f04-a92b-24d917d9ecba'::uuid
);

-- Permite que usuários autenticados leiam SOMENTE as capas na pasta capas/.
-- Os arquivos de áudio continuam protegidos pelas políticas já existentes.
DROP POLICY IF EXISTS "Admin consulta capas Musicas VYBE" ON storage.objects;
DROP POLICY IF EXISTS "Usuarios leem capas VYBE" ON storage.objects;
CREATE POLICY "Usuarios leem capas VYBE"
ON storage.objects
FOR SELECT
TO authenticated
USING (
  bucket_id = 'Musicas'
  AND (
    name LIKE 'capas/%'
    OR auth.uid() = '58d327b0-155b-4f04-a92b-24d917d9ecba'::uuid
  )
);

-- Observação: o aplicativo gera um caminho aleatório para cada capa e não sobrescreve arquivos.
-- Por isso, a política de UPDATE não é necessária. Mantenha as políticas existentes de áudio.
