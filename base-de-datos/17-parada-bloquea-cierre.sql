-- 17 · Una parada técnica abierta bloquea el cierre de la jornada.
-- Vale para el chofer (Finalizar jornada) y para despacho/admin (Cerrar jornada en Jornadas),
-- porque los dos caminos pasan por f_jornada_cerrar.
-- Antes la jornada cerraba la parada sola; ahora hay que cerrar la parada primero
-- (el chofer con «Unidad en operación» o despacho con el botón Cerrar de la tabla de paradas).
-- Se puede ejecutar varias veces.

create or replace function f_jornada_cerrar(p_id text) returns jsonb language plpgsql as $$
declare j jornadas; p paradas;
begin
  select * into j from jornadas where id = p_id and estado = 'activa';
  if j.id is null then perform e('Esa jornada ya no está activa.'); end if;
  select * into p from paradas
   where (jornada_id = j.id or (chofer_id = j.chofer_id and j.chofer_id <> '')) and estado = 'abierta'
   order by inicio desc limit 1;
  if p.id is not null then
    perform e('No se puede terminar la jornada: ' || coalesce(nullif(trim(j.chofer), ''), 'el chofer')
      || ' tiene una parada técnica abierta (' || coalesce(nullif(p.motivo, ''), 'sin motivo')
      || ', desde las ' || hhmm(p.inicio) || '). Primero hay que cerrar la parada.');
  end if;
  update jornadas set fin = now(), estado = 'cerrada' where id = j.id;
  update viajes set estado = 'liberado', liberado = now(), auto = false where chofer_id = j.chofer_id and estado = 'activo' and paso = 0;
  perform audit('jornada_cerrar', 'Cerró jornada ' || p_id);
  return 'true';
end $$;
