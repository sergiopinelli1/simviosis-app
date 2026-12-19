-- Sergio 19/12: en los protocolos la cámara va siempre antes que la luz. Aplicado en producción como dato.
-- (schema.sql conserva el orden viejo de la semilla porque las pruebas dependen de él.)
update public.ofertas set pasos = jsonb_build_array(pasos->1, pasos->0, pasos->2)
where id in ('lon-1', 'lon-3', 'bie-1') and pasos->0->>'k' = 'luz' and pasos->1->>'k' = 'hiper';
