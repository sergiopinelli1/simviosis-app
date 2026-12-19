-- Sergio 19/12: la secuencia es siempre cámara → luz → botas → crio → sauna; el contraste (ciclos sauna/crio) al final.
-- Solo datos: reordena los pasos de los bloques de protocolos, pass day y los protocolos personales.
-- Los turnos ya reservados guardan sus propios pasos y no se tocan.
-- (schema.sql conserva el orden viejo de la semilla porque las pruebas dependen de él.)
create or replace function pg_temp.ordenar(p jsonb) returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg(s order by array_position(array['hiper','luz','botas','crio','sauna','contraste'], s->>'k'), o), '[]'::jsonb)
  from jsonb_array_elements(p) with ordinality e(s, o)
$$;
update public.ofertas set pasos = pg_temp.ordenar(pasos)
where jsonb_array_length(pasos) > 1 and pasos <> pg_temp.ordenar(pasos);
update public.clientes set bloques = (
  select jsonb_agg(b || jsonb_build_object('steps', pg_temp.ordenar(b->'steps')) order by o)
  from jsonb_array_elements(bloques) with ordinality e(b, o))
where bloques is not null and jsonb_typeof(bloques) = 'array';
