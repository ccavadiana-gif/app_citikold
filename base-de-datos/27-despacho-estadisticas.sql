-- 27 · El usuario de despacho (los 2 asistentes) puede consultar Estadísticas
-- Agrega el permiso 'estadisticas' al rol despacho en la función auth(). Solo lectura: no da acceso a facturación,
-- conciliación ni mantenimiento. YA APLICADO en producción el 12 dic 2026 (probado antes en transacción revertida).
-- Idempotente.
do $$
declare d text := pg_get_functiondef('public.auth(text,text)'::regprocedure); viejo text := E'''paradaCerrarAdmin'']';
begin
  if d like E'%paradaCerrarAdmin'',''estadisticas''%' then return; end if;
  if (length(d) - length(replace(d, viejo, ''))) <> length(viejo) then raise exception 'marcador no único'; end if;
  execute replace(d, viejo, E'''paradaCerrarAdmin'',''estadisticas'']');
end $$;
