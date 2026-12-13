-- 24 · Tiempos por tramo en Estadísticas (carga, traslado, descarga)
-- Cambio ADITIVO: f_estadisticas() devuelve lo mismo de antes y agrega 5 valores al final de cada fila de 'rows'
-- (posiciones 13 a 17, en minutos con un decimal; null si falta una marcación o la hora quedó al revés):
--   13 espera en carga      llegada a carga (t1) → cargando (t2)
--   14 cargando             cargando (t2) → salida de carga (t3)
--   15 traslado             salida de carga (t3) → llegada a descarga (t4)
--   16 espera en descarga   llegada a descarga (t4) → ingreso a descargar (t5)
--   17 descargando          ingreso a descargar (t5) → salida de descarga (t6)
-- La versión anterior de la app ignora los valores extra, así que se puede aplicar antes de publicar el front.
-- Rollback: volver a correr la definición de f_estadisticas() de 02-app.sql (con SET search_path igual que abajo).

create or replace function f_estadisticas() returns jsonb language plpgsql stable set search_path to 'public', 'extensions' as $$
declare rows jsonb; par jsonb; corte text;
begin
  if not coalesce((cfg('estadActiva') #>> '{}')::boolean, true) then
    return jsonb_build_object('rows', '[]'::jsonb, 'app', 0, 'hist', 0, 'corte', '', 'aviso', '', 'now', ms(now()), 'inactiva', true);
  end if;
  select coalesce(jsonb_agg(jsonb_build_array(iso(v.t6), hhmm(v.t6), v.chofer, v.placa, upper(v.turno), v.origen, v.destino,
            hhmm(v.t2), hhmm(v.t3), hhmm(v.t5), hhmm(v.t6), v.observaciones,
            coalesce(to_jsonb(round(ciclo(v.id, v.placa, v.t1, v.estado) / 6000.0) / 10), '""'::jsonb),
            case when v.t1 is null or v.t2 is null or v.t2 < v.t1 then null else round(extract(epoch from v.t2 - v.t1) / 6) / 10 end,
            case when v.t2 is null or v.t3 is null or v.t3 < v.t2 then null else round(extract(epoch from v.t3 - v.t2) / 6) / 10 end,
            case when v.t3 is null or v.t4 is null or v.t4 < v.t3 then null else round(extract(epoch from v.t4 - v.t3) / 6) / 10 end,
            case when v.t4 is null or v.t5 is null or v.t5 < v.t4 then null else round(extract(epoch from v.t5 - v.t4) / 6) / 10 end,
            case when v.t5 is null or v.t6 is null or v.t6 < v.t5 then null else round(extract(epoch from v.t6 - v.t5) / 6) / 10 end
          ) order by v.creado), '[]'),
         min(iso(v.t6))
    into rows, corte
    from viajes v
   where v.creado > now() - make_interval(days => cfg_num('estadDias')::int)
     and v.estado = 'finalizado' and v.t6 is not null and v.t2 is not null and upper(v.proyecto) = 'TPG';
  select coalesce(jsonb_agg(jsonb_build_array(iso(p.inicio - interval '7 hours'), p.turno, p.placa, p.chofer, p.motivo, p.detalle,
            ms(p.inicio), ms(p.fin)) order by p.creado), '[]')
    into par from (select * from paradas where upper(proyecto) = 'TPG' order by creado desc limit 5000) p;
  return jsonb_build_object('rows', rows, 'par', par, 'app', jsonb_array_length(rows), 'hist', 0, 'corte', coalesce(corte, ''), 'aviso', '', 'now', ms(now()));
end $$;
