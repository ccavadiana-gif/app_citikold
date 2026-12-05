-- Estado de placa "Trabajando en otro proyecto" (la nota dice en cuál).
-- Requiere haber ejecutado antes 16-estado-placas.sql. Se puede ejecutar más de una vez.
-- - Esa placa sigue siendo asignable (habilitada = true), igual que una Operativa.
-- - Es solo ampliar la lista de estados permitidos; no cambia ni borra datos existentes.

alter table placas drop constraint if exists placas_estado_ok;
alter table placas add constraint placas_estado_ok
  check (estado in ('Operativa', 'Trabajando en otro proyecto', 'En taller', 'Fuera de servicio'));

-- Mantiene estado y habilitada de acuerdo: Operativa y Trabajando en otro proyecto = habilitada
do $$
declare d text := pg_get_functiondef('public.placas_estado_sync()'::regprocedure);
        m text := $m$new.habilitada := new.estado = 'Operativa';$m$;
begin
  if d like '%Trabajando en otro proyecto%' then return; end if;
  if d not like '%' || m || '%' then raise exception 'marcador no encontrado en placas_estado_sync'; end if;
  execute replace(d, m, $m$new.habilitada := new.estado in ('Operativa', 'Trabajando en otro proyecto');$m$);
end $$;

-- Cambiar el estado de placas: acepta el estado nuevo
do $$
declare d text := pg_get_functiondef('public.f_placa_estado(jsonb,text,text)'::regprocedure);
        m text := $m$('Operativa', 'En taller', 'Fuera de servicio')$m$;
begin
  if d like '%Trabajando en otro proyecto%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador no único en f_placa_estado'; end if;
  d := replace(d, m, $m$('Operativa', 'Trabajando en otro proyecto', 'En taller', 'Fuera de servicio')$m$);
  d := replace(d, 'Elige el estado: Operativa, En taller o Fuera de servicio.', 'Elige el estado: Operativa, Trabajando en otro proyecto, En taller o Fuera de servicio.');
  execute d;
end $$;

-- Revisión: placas por proyecto y estado
select proyecto, estado, habilitada, count(*) from placas group by 1, 2, 3 order by 1, 2, 3;
