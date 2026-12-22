-- Sergio 22/12: más opciones para tocar en el diario ("Comí mal", etc.) y tope de largo para el texto del audio.
alter table public.diario drop constraint if exists diario_actividades_check;
alter table public.diario add constraint diario_actividades_check check (actividades <@ array['entrene', 'dormi', 'sano', 'trabajo', 'estres', 'medite', 'social', 'naturaleza', 'alcohol', 'pantallas', 'dolor', 'descanso',
  'comi_mal', 'dormi_mal', 'sedentario', 'fume', 'cafe', 'poca_agua']::text[]);
alter table public.diario drop constraint if exists diario_transcripcion_check;
alter table public.diario add constraint diario_transcripcion_check check (char_length(transcripcion) <= 10000);
