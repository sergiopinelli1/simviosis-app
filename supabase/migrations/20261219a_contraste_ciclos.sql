-- Contraste con ciclos (Sergio 19/12): opcional { sauna, crio, n }; el total pasa a ser n × (sauna + crio).
create or replace function public.normalizar_paso(st jsonb) returns jsonb
language plpgsql immutable as $$
declare m int := (st->>'min')::int; k text := st->>'k'; c jsonb := st->'ciclo'; cs int; cc int; cn int;
begin
  if k = 'contraste' and c is not null and jsonb_typeof(c) = 'object' then
    cs := (c->>'sauna')::int; cc := (c->>'crio')::int; cn := (c->>'n')::int;
    if cs is null or cs not between 1 and 30 or cc is null or cc not between 1 and 15 or cn is null or cn not between 1 and 10 then
      raise exception 'Ciclos de contraste inválidos';
    end if;
    m := cn * (cs + cc);
  end if;
  if m is null or m not between 1 and 180 then raise exception 'Minutos inválidos'; end if;
  return case k
    when 'hiper' then jsonb_build_object('k', k, 'label', 'Cámara hiperbárica', 'res', '["hiper"]'::jsonb, 'min', m)
    when 'luz' then jsonb_build_object('k', k, 'label', 'Luz roja', 'res', '["luz"]'::jsonb, 'min', m)
    when 'botas' then jsonb_build_object('k', k, 'label', 'Botas de compresión', 'res', '["botas"]'::jsonb, 'min', m)
    when 'sauna' then jsonb_build_object('k', k, 'label', 'Sauna seco', 'res', '["sauna"]'::jsonb, 'min', m)
    when 'crio' then jsonb_build_object('k', k, 'label', 'Crioterapia', 'res', '["crio"]'::jsonb, 'min', m)
    when 'contraste' then jsonb_build_object('k', k, 'label', 'Contraste', 'res', '["sauna","crio"]'::jsonb, 'min', m)
      || case when cn is not null then jsonb_build_object('ciclo', jsonb_build_object('sauna', cs, 'crio', cc, 'n', cn)) else '{}'::jsonb end
  end;
end $$;
