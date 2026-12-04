-- =====================================================================
-- 15 · Página del cliente: viajes que quedan abiertos del turno anterior
-- Antes: el cliente solo veía viajes marcados con el turno en curso; un viaje del diurno
-- que seguía abierto después de las 19:00 desaparecía (y al cerrarse no contaba en ningún turno).
-- Ahora: ve también los viajes en curso de las últimas 24 h aunque sean de otro turno (la
-- página los marca «Turno anterior»), y los finalizados cuentan en el turno en que terminaron.
-- Se puede ejecutar más de una vez. Requiere 14-acceso-cliente.sql.
-- =====================================================================
create or replace function cliente_viajes() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare c clientes_acceso; h int := hora_ec(now()); med timestamptz := (dia_ec(now())::text || ' 00:00:00-05')::timestamptz;
        ini timestamptz; fin timestamptz; tn text := turno_de(now());
begin
  select ca.* into c from clientes_acceso ca join auth.users u on lower(u.email) = ca.correo
   where u.id = auth.uid() and ca.activo;
  if c.correo is null then
    raise exception using message = 'Tu usuario no tiene acceso a esta pantalla. Escribe a Citikold.', errcode = '42501';
  end if;
  ini := case when h >= 7 and h < 19 then med + interval '7 hours' when h >= 19 then med + interval '19 hours' else med - interval '5 hours' end;
  fin := ini + interval '12 hours';
  return jsonb_build_object('now', ms(now()), 'ini', ms(ini), 'turno', tn, 'nombre', c.nombre, 'cliente', c.cliente,
    'viajes', (select coalesce(jsonb_agg(jsonb_build_object('chofer', v.chofer, 'viaje_no', v.viaje_no, 'placa', v.placa,
                 'contenedor', v.contenedor, 'medida', v.medida, 'origen', v.origen, 'destino', v.destino,
                 'paso', v.paso, 'estado', v.estado, 'turno', v.turno, 'creado', ms(v.creado),
                 't1', ms(v.t1), 't2', ms(v.t2), 't3', ms(v.t3), 't4', ms(v.t4), 't5', ms(v.t5), 't6', ms(v.t6)) order by v.creado), '[]')
               from viajes v
              where v.creado > ini - interval '1 day'
                and (c.cliente = '' or v.operacion = c.cliente)
                and ((v.estado = 'activo' and (v.turno = tn or v.creado > now() - interval '24 hours'))
                  or (v.estado = 'finalizado' and v.t6 >= ini and v.t6 < fin))));
end $$;
revoke all on function cliente_viajes() from public, anon, authenticated;
grant execute on function cliente_viajes() to authenticated;
