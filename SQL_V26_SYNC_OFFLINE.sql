-- Execute uma vez no SQL Editor do Supabase.
-- Sincroniza a seleção de músicas do catálogo por conta, não os arquivos locais.
create table if not exists public.vybe_offline_tracks (
 user_id uuid not null references auth.users(id) on delete cascade,
 track_id text not null,
 primary key (user_id, track_id)
);
alter table public.vybe_offline_tracks enable row level security;
drop policy if exists vybe_offline_own on public.vybe_offline_tracks;
create policy vybe_offline_own on public.vybe_offline_tracks for all to authenticated
 using (auth.uid() = user_id) with check (auth.uid() = user_id);
grant select, insert, delete, update on public.vybe_offline_tracks to authenticated;
