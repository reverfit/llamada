-- App Llamada, parte 5: suenan el iPhone y el reloj a la vez; cada uno mira si ya se cogio en el otro.
begin;
create function public.llamada_estado(p_secreto text, p_id uuid)
returns text language plpgsql security definer set search_path = public as $$
declare v text;
begin
  perform public.llamada_comprobar(p_secreto);
  select estado into v from public.llamada where id = p_id;
  return v;
end $$;
revoke all on function public.llamada_estado(text, uuid) from public;
grant execute on function public.llamada_estado(text, uuid) to anon;
commit;
