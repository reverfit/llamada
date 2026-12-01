-- App Llamada, parte 3: frase rapida del chat ("lo miro") sin ponerse a escuchar.
begin;
alter table public.llamada_turno add column sigue boolean not null default false;
drop function public.llamada_leer(text, uuid, bigint);
create function public.llamada_leer(p_secreto text, p_id uuid, p_desde bigint)
returns table (id bigint, texto text, fin boolean, sigue boolean) language plpgsql security definer set search_path = public as $$
begin
  perform public.llamada_comprobar(p_secreto);
  return query select t.id, t.texto, t.fin, t.sigue from public.llamada_turno t
    where t.llamada_id = p_id and t.quien = 'claude' and t.id > coalesce(p_desde, 0) order by t.id;
end $$;
revoke all on function public.llamada_leer(text, uuid, bigint) from public;
grant execute on function public.llamada_leer(text, uuid, bigint) to anon;
commit;
