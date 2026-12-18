-- Precios de Sergio 18/12: pass day $80.000 / con cámara $160.000; toallón $3.500 por día y $40.000 por mes.
insert into public.precios (id, monto) values ('pd', 80000), ('pd-c', 80000), ('pd-cam', 160000), ('pd-cam-c', 160000), ('toallon-dia', 3500), ('toallon-mes', 40000)
on conflict (id) do update set monto = excluded.monto, actualizado_at = now();
-- Los clientes no ven ningún precio (Sergio 18/12): todo sigue siendo solo del host.
