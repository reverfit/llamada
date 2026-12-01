-- App Llamada (uso personal): avisos urgentes de Claude como llamada de telefono.
-- Solo crea dos tablas nuevas y dos funciones; no toca nada que exista.
begin;

create table public.llamada_dispositivo (
  id int primary key default 1 check (id = 1),
  token text not null,
  entorno text not null,
  actualizado timestamptz not null default now()
);

create table public.llamada (
  id uuid primary key default gen_random_uuid(),
  de text,
  mensaje text not null,
  estado text not null default 'enviando',
  respuesta text,
  creada timestamptz not null default now(),
  actualizada timestamptz not null default now()
);

-- Sin politicas: solo la service_role (la orden llamame.py del Mac) lee y escribe las tablas.
alter table public.llamada_dispositivo enable row level security;
alter table public.llamada enable row level security;
revoke all on table public.llamada_dispositivo from anon, authenticated;
revoke all on table public.llamada from anon, authenticated;

-- La app del iPhone solo puede usar estas dos funciones, y solo con su clave secreta.
create function public.llamada_registrar(p_secreto text, p_token text, p_entorno text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if encode(sha256(convert_to(coalesce(p_secreto, ''), 'UTF8')), 'hex') <> '__HUELLA_DEL_SECRETO__' then
    raise exception 'no autorizado';
  end if;
  insert into public.llamada_dispositivo (id, token, entorno, actualizado)
  values (1, p_token, p_entorno, now())
  on conflict (id) do update set token = excluded.token, entorno = excluded.entorno, actualizado = now();
end $$;

create function public.llamada_contestar(p_secreto text, p_id uuid, p_estado text, p_respuesta text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if encode(sha256(convert_to(coalesce(p_secreto, ''), 'UTF8')), 'hex') <> '__HUELLA_DEL_SECRETO__' then
    raise exception 'no autorizado';
  end if;
  if p_estado not in ('sonando', 'descolgada', 'contestada', 'colgada', 'rechazada', 'sin_respuesta', 'ocupada', 'error') then
    raise exception 'estado no valido';
  end if;
  update public.llamada
     set estado = p_estado, respuesta = coalesce(p_respuesta, respuesta), actualizada = now()
   where id = p_id;
end $$;

revoke all on function public.llamada_registrar(text, text, text) from public;
revoke all on function public.llamada_contestar(text, uuid, text, text) from public;
grant execute on function public.llamada_registrar(text, text, text) to anon;
grant execute on function public.llamada_contestar(text, uuid, text, text) to anon;

commit;
