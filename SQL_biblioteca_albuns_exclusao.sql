-- VYBE: organização de álbuns e exclusão administrativa da biblioteca.
-- Seguro para executar uma vez: adiciona coluna sem apagar músicas ou cadastros existentes.

ALTER TABLE public.vybe_musicas
  ADD COLUMN IF NOT EXISTS album_nome TEXT;

ALTER TABLE public.vybe_musicas ENABLE ROW LEVEL SECURITY;

-- Somente administradores cadastrados em vybe_admins podem excluir registros musicais.
DROP POLICY IF EXISTS "Admin exclui musicas VYBE" ON public.vybe_musicas;
CREATE POLICY "Admin exclui musicas VYBE"
ON public.vybe_musicas
FOR DELETE TO authenticated
USING (EXISTS (
  SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid()
));

-- Somente administradores podem remover arquivos do bucket privado Musicas.
DROP POLICY IF EXISTS "Admin remove arquivos Musicas VYBE" ON storage.objects;
CREATE POLICY "Admin remove arquivos Musicas VYBE"
ON storage.objects
FOR DELETE TO authenticated
USING (
  bucket_id = 'Musicas'
  AND EXISTS (SELECT 1 FROM public.vybe_admins a WHERE a.id = auth.uid())
);

-- O upload existente continua usando as políticas já configuradas.
