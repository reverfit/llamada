-- App Llamada, parte 2: conversacion con idas y vueltas y llamadas tuyas a tus chats.
-- Solo anade columnas a la tabla llamada (suya, de hoy), dos tablas nuevas y funciones nuevas.
begin;

alter table public.llamada add column sentido text not null default 'entrante';
alter table public.llamada add column chat text;
alter table public.llamada add column sesion text;
alter table public.llamada add column resumen_hecho boolean not null default false;

create table public.llamada_turno (
  id bigserial primary key,
  llamada_id uuid not null references public.llamada (id) on delete cascade,
  quien text not null check (quien in ('usuario', 'claude')),
  texto text not null,
  fin boolean not null default false,
  atendido boolean not null default false,
  creado timestamptz not null default now()
);
create index llamada_turno_llamada on public.llamada_turno (llamada_id, id);

create table public.llamada_chat (
  id text primary key,
  nombre text not null,
  orden int not null default 0
);

alter table public.llamada_turno enable row level security;
alter table public.llamada_chat enable row level security;
revoke all on table public.llamada_turno from anon, authenticated;
revoke all on table public.llamada_chat from anon, authenticated;
revoke all on sequence public.llamada_turno_id_seq from anon, authenticated;

create function public.llamada_comprobar(p_secreto text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if encode(sha256(convert_to(coalesce(p_secreto, ''), 'UTF8')), 'hex') <> '__HUELLA_DEL_SECRETO__' then
    raise exception 'no autorizado';
  end if;
end $$;

create function public.llamada_chats(p_secreto text)
returns table (id text, nombre text, orden int) language plpgsql security definer set search_path = public as $$
begin
  perform public.llamada_comprobar(p_secreto);
  return query select c.id, c.nombre, c.orden from public.llamada_chat c order by c.orden, c.nombre;
end $$;

create function public.llamada_iniciar(p_secreto text, p_chat text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_nombre text;
begin
  perform public.llamada_comprobar(p_secreto);
  select nombre into v_nombre from public.llamada_chat where id = p_chat;
  if v_nombre is null then raise exception 'chat no encontrado'; end if;
  insert into public.llamada (sentido, chat, de, mensaje, estado)
  values ('saliente', p_chat, v_nombre, '', 'descolgada') returning id into v_id;
  return v_id;
end $$;

create function public.llamada_decir(p_secreto text, p_id uuid, p_texto text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_id bigint;
begin
  perform public.llamada_comprobar(p_secreto);
  insert into public.llamada_turno (llamada_id, quien, texto) values (p_id, 'usuario', p_texto) returning id into v_id;
  update public.llamada set actualizada = now() where id = p_id;
  return v_id;
end $$;

create function public.llamada_leer(p_secreto text, p_id uuid, p_desde bigint)
returns table (id bigint, texto text, fin boolean) language plpgsql security definer set search_path = public as $$
begin
  perform public.llamada_comprobar(p_secreto);
  return query select t.id, t.texto, t.fin from public.llamada_turno t
    where t.llamada_id = p_id and t.quien = 'claude' and t.id > coalesce(p_desde, 0) order by t.id;
end $$;

revoke all on function public.llamada_comprobar(text) from public, anon, authenticated;
revoke all on function public.llamada_chats(text) from public;
revoke all on function public.llamada_iniciar(text, text) from public;
revoke all on function public.llamada_decir(text, uuid, text) from public;
revoke all on function public.llamada_leer(text, uuid, bigint) from public;
grant execute on function public.llamada_chats(text) to anon;
grant execute on function public.llamada_iniciar(text, text) to anon;
grant execute on function public.llamada_decir(text, uuid, text) to anon;
grant execute on function public.llamada_leer(text, uuid, bigint) to anon;

commit;
