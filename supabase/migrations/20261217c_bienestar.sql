-- 17/12 (3): Membresía Bienestar (web, página de longevidad): 3 bloques + 1 sauna libre por semana.
insert into public.protocolos (id, nombre, nombre_largo, orden, por_semana) values ('bienestar', 'Bienestar', 'Membresía Bienestar', 6, 3) on conflict (id) do nothing;
insert into public.ofertas (id, protocolo_id, nombre, bloque, pasos, orden) values
  ('bie-1', 'bienestar', 'Bienestar · Bloque 1', 'Bloque 1', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"hiper","label":"Cámara hiperbárica","res":["hiper"],"min":70},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20}]'::jsonb, 40),
  ('bie-2', 'bienestar', 'Bienestar · Bloque 2', 'Bloque 2', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20}]'::jsonb, 41),
  ('bie-3', 'bienestar', 'Bienestar · Bloque 3', 'Bloque 3', '[{"k":"luz","label":"Luz roja","res":["luz"],"min":24},{"k":"sauna","label":"Sauna seco","res":["sauna"],"min":20},{"k":"crio","label":"Crioterapia","res":["crio"],"min":3}]'::jsonb, 42)
on conflict (id) do nothing;
update public.protocolos set extras = normalizar_pasos('[{"k":"sauna","min":20}]'::jsonb, 10) where id = 'bienestar';
