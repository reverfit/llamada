-- App Llamada, parte 4: el Apple Watch.
-- El reloj no sabe pasar la voz a texto: graba lo que dices tú, lo deja aqui y el Mac lo transcribe.
-- Solo crea dos tablas nuevas y dos funciones; no toca nada que exista.
begin;

create table public.llamada_reloj (
  id int primary key default 1 check (id = 1),
  token text not null,
  entorno text not null,
  activo boolean not null default true,   -- true: las llamadas suenan en el reloj en vez de en el iPhone
  actualizado timestamptz not null default now()
);

create table public.llamada_audio (
  id bigserial primary key,
  llamada_id uuid not null references public.llamada (id) on delete cascade,
  audio text not null,                    -- m4a en base64
  hecho boolean not null default false,
  creado timestamptz not null default now()
);
create index llamada_audio_pendiente on public.llamada_audio (hecho, id);

alter table public.llamada_reloj enable row level security;
alter table public.llamada_audio enable row level security;
revoke all on table public.llamada_reloj from anon, authenticated;
revoke all on table public.llamada_audio from anon, authenticated;
revoke all on sequence public.llamada_audio_id_seq from anon, authenticated;

create function public.llamada_registrar_reloj(p_secreto text, p_token text, p_entorno text, p_activo boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.llamada_comprobar(p_secreto);
  insert into public.llamada_reloj (id, token, entorno, activo, actualizado)
  values (1, p_token, p_entorno, coalesce(p_activo, true), now())
  on conflict (id) do update set token = excluded.token, entorno = excluded.entorno,
    activo = excluded.activo, actualizado = now();
end $$;

create function public.llamada_oir(p_secreto text, p_id uuid, p_audio text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  perform public.llamada_comprobar(p_secreto);
  if length(p_audio) > 3000000 then raise exception 'audio demasiado largo'; end if;
  insert into public.llamada_audio (llamada_id, audio) values (p_id, p_audio) returning id into v_id;
  update public.llamada set actualizada = now() where id = p_id;
  return v_id;
end $$;

revoke all on function public.llamada_registrar_reloj(text, text, text, boolean) from public;
revoke all on function public.llamada_oir(text, uuid, text) from public;
grant execute on function public.llamada_registrar_reloj(text, text, text, boolean) to anon;
grant execute on function public.llamada_oir(text, uuid, text) to anon;

commit;
