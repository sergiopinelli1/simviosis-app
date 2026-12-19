-- Sergio 19/12: el host puede corregir un pago (fecha y monto) además de eliminarlo.
drop policy if exists "host edita pagos" on public.pagos;
create policy "host edita pagos" on public.pagos for update using (es_host()) with check (es_host());
