-- Cubo público para las frases grabadas con la voz de Google y el «sigo vivo» del Mac.
-- Solo admite mp3; los nombres llevan la huella del texto, así que desde fuera no se pueden adivinar.
insert into storage.buckets (id, name, public, allowed_mime_types)
values ('llamada-voz', 'llamada-voz', true, array['audio/mpeg'])
on conflict (id) do nothing;
