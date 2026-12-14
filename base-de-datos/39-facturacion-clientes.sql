-- 39 · Facturación por cliente (etapa 4 del TMS): prefacturas / liquidaciones. Solo administrador.
-- REQUIERE haber ejecutado antes 36 (clientes y tarifas), 37 (forma de pago) y 38 (órdenes de servicio).
-- NO es facturación electrónica del SRI: solo guarda una liquidación interna para revisar, exportar y enviar al cliente.
-- Cómo funciona:
--  - Se elige cliente y periodo (fechas de Ecuador, igual que el avance de las órdenes de servicio). Entran los viajes
--    FINALIZADOS con viajes.operacion = cliente. Los viajes no se tocan.
--  - Cada viaje se valora con la tarifa vigente del cliente en la fecha del viaje (activa, cobro por Viaje o Contenedor).
--    Si hay varias, gana la más específica (origen y destino coinciden > solo uno > ninguno) y luego la de vigencia más reciente.
--    Sin tarifa → el viaje queda señalado «Sin tarifa» y NO entra en la prefactura (se puede corregir la tarifa y volver a calcular).
--  - Cada viaje se liga a la orden de servicio (y su OC) del mismo cliente, fecha y ruta, si existe.
--  - Un viaje no puede estar en dos prefacturas vigentes. Al anular una prefactura, sus viajes quedan libres otra vez.
--  - Al emitir se guarda una copia (valores, tarifa, orden, OC) para que no cambie si luego cambian las tarifas.
--  - Vencimiento = fecha de emisión + días de crédito del cliente (Crédito); en las demás formas de pago vence el mismo día.
--  - Valores en USD, sin impuestos (el IVA lo agrega el comprobante electrónico oficial, que se emite fuera de la app).
-- Idempotente. Deshacer: 39-facturacion-clientes-rollback.sql

do $$ begin
  if to_regclass('public.clientes') is null or to_regclass('public.tarifas') is null then
    raise exception 'Primero ejecuta 36-clientes-tarifas.sql.';
  end if;
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'clientes' and column_name = 'forma_pago') then
    raise exception 'Primero ejecuta 37-forma-pago-clientes.sql.';
  end if;
  if to_regclass('public.ordenes_servicio') is null then
    raise exception 'Primero ejecuta 38-ordenes-servicio.sql.';
  end if;
end $$;

create table if not exists prefacturas (
  id            bigint generated always as identity primary key,
  numero        text not null default '',          -- PF-0001, se asigna al emitir
  cliente_id    bigint not null references clientes (id),
  fecha_desde   date not null,
  fecha_hasta   date not null,
  fecha_emision date not null,
  fecha_vence   date not null,
  forma_pago    text not null default 'Contado',   -- copia de la forma de pago del cliente al emitir
  plazo_dias    int not null default 0,
  cantidad      int not null check (cantidad > 0),
  total         numeric(14,2) not null check (total >= 0),
  estado        text not null default 'Emitida' check (estado in ('Emitida','Pagada','Anulada')),
  nota          text not null default '',
  creado        timestamptz not null default now(),
  por           text not null default '',
  check (fecha_hasta >= fecha_desde)
);
create unique index if not exists prefacturas_numero on prefacturas (numero);
create index if not exists prefacturas_cliente on prefacturas (cliente_id, fecha_desde);

create table if not exists prefactura_lineas (
  id            bigint generated always as identity primary key,
  prefactura_id bigint not null references prefacturas (id) on delete cascade,
  viaje_id      text not null,
  vigente       boolean not null default true,     -- false cuando la prefactura se anula: el viaje queda libre
  fecha         date not null,
  placa         text not null default '',
  chofer        text not null default '',
  contenedor    text not null default '',
  medida        text not null default '',
  origen        text not null default '',
  destino       text not null default '',
  servicio      text not null default '',
  unidad_cobro  text not null default 'Viaje',
  valor         numeric(12,2) not null check (valor >= 0),
  tarifa_id     bigint references tarifas (id) on delete set null,
  orden_id      bigint references ordenes_servicio (id) on delete set null,
  orden_numero  text not null default '',
  oc_numero     text not null default ''
);
create unique index if not exists prefactura_lineas_viaje on prefactura_lineas (viaje_id) where vigente;
create index if not exists prefactura_lineas_pf on prefactura_lineas (prefactura_id);

alter table prefacturas enable row level security;
alter table prefactura_lineas enable row level security;
revoke all on prefacturas, prefactura_lineas from public, anon, authenticated;

-- Viajes del cliente en el periodo, valorados y ligados a su orden/OC. No guarda nada.
create or replace function f_fact_calcular(p_cliente bigint, p_desde date, p_hasta date) returns jsonb
language plpgsql stable as $$
declare c clientes; hoy date := (now() at time zone 'America/Guayaquil')::date; lin jsonb; venc date;
begin
  select * into c from clientes where id = p_cliente;
  if c.id is null then perform e('Elige el cliente.'); end if;
  if p_desde is null or p_hasta is null then perform e('Elige el periodo: fecha desde y fecha hasta.'); end if;
  if p_hasta < p_desde then perform e('La fecha hasta no puede ser anterior a la fecha desde.'); end if;
  if p_hasta - p_desde > 92 then perform e('El periodo máximo es de 93 días. Elige un rango más corto.'); end if;

  select coalesce(jsonb_agg(l order by (l ->> 'creado'), l ->> 'id'), '[]'::jsonb) into lin from (
    select jsonb_build_object(
      'id', v.id, 'fecha', v.dia::text, 'creado', v.creado, 'placa', v.placa, 'chofer', v.chofer, 'contenedor', v.contenedor,
      'medida', v.medida, 'origen', v.origen, 'destino', v.destino,
      'servicio', k.cs -> 0 ->> 'servicio', 'unidad_cobro', k.cs -> 0 ->> 'unidad', 'valor', (k.cs -> 0 ->> 'valor')::numeric,
      'tarifa_id', (k.cs -> 0 ->> 'id')::bigint,
      'orden_id', o.id, 'orden_numero', o.numero, 'oc_numero', oc.numero,
      'facturado_en', p.numero,
      'estado', case when p.id is not null then 'facturado' when jsonb_array_length(k.cs) = 0 then 'sin_tarifa' else 'ok' end,
      'varias_tarifas', jsonb_array_length(k.cs) > 1 and exists (
          select 1 from jsonb_array_elements(k.cs) e1
           where (e1 ->> 'spec') = (k.cs -> 0 ->> 'spec') and (e1 ->> 'valor')::numeric <> (k.cs -> 0 ->> 'valor')::numeric),
      'tarifa_por_tiempo', jsonb_array_length(k.cs) = 0 and exists (
          select 1 from tarifas t where t.cliente_id = c.id and t.activo and t.unidad_cobro not in ('Viaje','Contenedor')
             and t.vigente_desde <= v.dia and (t.vigente_hasta is null or t.vigente_hasta >= v.dia)),
      'valor_orden_dif', o.id is not null and o.valor_unit > 0 and jsonb_array_length(k.cs) > 0 and o.valor_unit <> (k.cs -> 0 ->> 'valor')::numeric,
      'valor_orden', case when o.id is not null and o.valor_unit > 0 then o.valor_unit end
    ) as l
    from (select vv.id, vv.creado, (vv.creado at time zone 'America/Guayaquil')::date as dia, vv.placa, vv.chofer, vv.contenedor, vv.medida, vv.origen, vv.destino
            from viajes vv
           where vv.estado = 'finalizado' and upper(btrim(vv.operacion)) = upper(btrim(c.nombre))
             and (vv.creado at time zone 'America/Guayaquil')::date between p_desde and p_hasta) v
    left join lateral (
      select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'servicio', t.servicio, 'unidad', t.unidad_cobro, 'valor', t.valor, 'spec', t.spec)
                               order by t.spec desc, t.vigente_desde desc, t.id desc), '[]'::jsonb) as cs
        from (select x.*, (btrim(x.origen) <> '')::int + (btrim(x.destino) <> '')::int as spec from tarifas x
               where x.cliente_id = c.id and x.activo and x.unidad_cobro in ('Viaje','Contenedor')
                 and x.vigente_desde <= v.dia and (x.vigente_hasta is null or x.vigente_hasta >= v.dia)
                 and (btrim(x.origen) = '' or upper(btrim(x.origen)) = upper(btrim(v.origen)))
                 and (btrim(x.destino) = '' or upper(btrim(x.destino)) = upper(btrim(v.destino)))) t
    ) k on true
    left join lateral (
      select os.* from ordenes_servicio os
       where os.cliente_id = c.id and os.estado <> 'Cancelada' and v.dia between os.fecha_inicio and os.fecha_fin
         and (btrim(os.origen) = '' or upper(btrim(os.origen)) = upper(btrim(v.origen)))
         and (btrim(os.destino) = '' or upper(btrim(os.destino)) = upper(btrim(v.destino)))
       order by (os.estado = 'Abierta') desc, (btrim(os.origen) <> '')::int + (btrim(os.destino) <> '')::int desc, os.id desc limit 1
    ) o on true
    left join ordenes_compra oc on oc.id = o.oc_id
    left join prefactura_lineas pl on pl.viaje_id = v.id and pl.vigente
    left join prefacturas p on p.id = pl.prefactura_id
  ) s;

  venc := hoy + case when c.forma_pago = 'Crédito' then c.plazo_dias else 0 end;
  return jsonb_build_object(
    'cliente', jsonb_build_object('id', c.id, 'nombre', c.nombre, 'razon_social', c.razon_social, 'ruc', c.ruc, 'direccion', c.direccion,
                                  'correo', c.correo, 'forma_pago', c.forma_pago, 'plazo_dias', c.plazo_dias),
    'desde', p_desde::text, 'hasta', p_hasta::text, 'emision', hoy::text, 'vence', venc::text,
    'lineas', lin);
end $$;

create or replace function f_prefacturas_listar() returns jsonb language sql stable as $$
  with hoy as (select (now() at time zone 'America/Guayaquil')::date as d)
  select jsonb_build_object(
    'hoy', (select d::text from hoy),
    'clientes', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nombre', nombre, 'activo', activo, 'forma_pago', forma_pago, 'plazo_dias', plazo_dias,
                          'tarifas', (select count(*) from tarifas t where t.cliente_id = clientes.id and t.activo)) order by activo desc, id) from clientes), '[]'::jsonb),
    'prefacturas', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'numero', p.numero, 'cliente_id', p.cliente_id, 'cliente', c.nombre, 'desde', p.fecha_desde::text, 'hasta', p.fecha_hasta::text,
        'emision', p.fecha_emision::text, 'vence', p.fecha_vence::text, 'forma_pago', p.forma_pago, 'plazo_dias', p.plazo_dias,
        'cantidad', p.cantidad, 'total', p.total, 'estado', p.estado, 'nota', p.nota, 'por', p.por,
        'vencida', p.estado = 'Emitida' and p.fecha_vence < (select d from hoy)) order by p.id desc)
        from (select * from prefacturas order by id desc limit 300) p join clientes c on c.id = p.cliente_id), '[]'::jsonb))
$$;

create or replace function f_prefactura_detalle(p_id bigint) returns jsonb language plpgsql stable as $$
declare p prefacturas; c clientes;
begin
  select * into p from prefacturas where id = p_id;
  if p.id is null then perform e('La prefactura ya no existe. Actualiza la pantalla.'); end if;
  select * into c from clientes where id = p.cliente_id;
  return jsonb_build_object(
    'prefactura', jsonb_build_object('id', p.id, 'numero', p.numero, 'cliente_id', c.id, 'cliente', c.nombre, 'razon_social', c.razon_social, 'ruc', c.ruc,
        'direccion', c.direccion, 'correo', c.correo, 'desde', p.fecha_desde::text, 'hasta', p.fecha_hasta::text, 'emision', p.fecha_emision::text,
        'vence', p.fecha_vence::text, 'forma_pago', p.forma_pago, 'plazo_dias', p.plazo_dias, 'cantidad', p.cantidad, 'total', p.total,
        'estado', p.estado, 'nota', p.nota, 'por', p.por),
    'lineas', coalesce((select jsonb_agg(jsonb_build_object(
        'id', l.viaje_id, 'fecha', l.fecha::text, 'placa', l.placa, 'chofer', l.chofer, 'contenedor', l.contenedor, 'medida', l.medida,
        'origen', l.origen, 'destino', l.destino, 'servicio', l.servicio, 'unidad_cobro', l.unidad_cobro, 'valor', l.valor,
        'orden_numero', l.orden_numero, 'oc_numero', l.oc_numero) order by l.fecha, l.id)
        from prefactura_lineas l where l.prefactura_id = p.id), '[]'::jsonb));
end $$;

-- Emite la prefactura: recalcula en el servidor (no confía en lo que muestra la pantalla) y guarda la copia.
create or replace function f_prefactura_emitir(a jsonb) returns jsonb language plpgsql as $$
declare
  calc jsonb; c clientes; d1 date; d2 date; excl text[]; n int; tot numeric(14,2); pid bigint; num text; hoy date := (now() at time zone 'America/Guayaquil')::date;
  venc date; sel jsonb;
begin
  begin d1 := (a ->> 'desde')::date; d2 := (a ->> 'hasta')::date; exception when others then perform e('El periodo no es válido.'); end;
  calc := f_fact_calcular(nullif(a ->> 'cliente_id', '')::bigint, d1, d2);
  select * into c from clientes where id = (calc -> 'cliente' ->> 'id')::bigint;
  excl := coalesce((select array_agg(x) from jsonb_array_elements_text(coalesce(a -> 'excluir', '[]'::jsonb)) x), array[]::text[]);
  select coalesce(jsonb_agg(l), '[]'::jsonb) into sel from jsonb_array_elements(calc -> 'lineas') l
   where l ->> 'estado' = 'ok' and not (l ->> 'id' = any (excl));
  n := jsonb_array_length(sel);
  select coalesce(sum((x ->> 'valor')::numeric), 0) into tot from jsonb_array_elements(sel) x;
  if n = 0 then perform e('No hay viajes con tarifa para facturar en ese periodo. Revisa las tarifas del cliente o el periodo.'); end if;
  venc := hoy + case when c.forma_pago = 'Crédito' then c.plazo_dias else 0 end;
  begin
    insert into prefacturas (cliente_id, fecha_desde, fecha_hasta, fecha_emision, fecha_vence, forma_pago, plazo_dias, cantidad, total, nota, por)
    values (c.id, d1, d2, hoy, venc, c.forma_pago, c.plazo_dias, n, tot, left(btrim(coalesce(a ->> 'nota', '')), 300), actor())
    returning id into pid;
    num := 'PF-' || lpad(pid::text, 4, '0');
    update prefacturas set numero = num where id = pid;
    insert into prefactura_lineas (prefactura_id, viaje_id, fecha, placa, chofer, contenedor, medida, origen, destino, servicio, unidad_cobro, valor, tarifa_id, orden_id, orden_numero, oc_numero)
    select pid, data ->> 'id', (data ->> 'fecha')::date, coalesce(data ->> 'placa', ''), coalesce(data ->> 'chofer', ''), coalesce(data ->> 'contenedor', ''),
           coalesce(data ->> 'medida', ''), coalesce(data ->> 'origen', ''), coalesce(data ->> 'destino', ''), coalesce(data ->> 'servicio', ''),
           coalesce(data ->> 'unidad_cobro', 'Viaje'), (data ->> 'valor')::numeric, nullif(data ->> 'tarifa_id', '')::bigint,
           nullif(data ->> 'orden_id', '')::bigint, coalesce(data ->> 'orden_numero', ''), coalesce(data ->> 'oc_numero', '')
      from jsonb_array_elements(sel) as t(data);
  exception when unique_violation then
    perform e('Alguno de esos viajes ya está en otra prefactura. Actualiza la pantalla y vuelve a calcular.');
  end;
  perform audit('facturacion', 'prefactura ' || num || ' · ' || c.nombre || ' · ' || n || ' viajes · $' || tot);
  return f_prefacturas_listar();
end $$;

create or replace function f_prefactura_estado(a jsonb) returns jsonb language plpgsql as $$
declare p prefacturas; est text := btrim(coalesce(a ->> 'estado', ''));
begin
  select * into p from prefacturas where id = nullif(a ->> 'id', '')::bigint;
  if p.id is null then perform e('La prefactura ya no existe. Actualiza la pantalla.'); end if;
  if est not in ('Emitida','Pagada','Anulada') then perform e('Estado no válido.'); end if;
  if p.estado = 'Anulada' then perform e('Una prefactura anulada no se puede reactivar. Genera una nueva con el periodo.'); end if;
  if est = p.estado then return f_prefacturas_listar(); end if;
  update prefacturas set estado = est where id = p.id;
  if est = 'Anulada' then update prefactura_lineas set vigente = false where prefactura_id = p.id; end if;
  perform audit('facturacion', 'prefactura ' || p.numero || ' · ' || est);
  return f_prefacturas_listar();
end $$;

revoke all on function f_fact_calcular(bigint, date, date) from public, anon, authenticated;
revoke all on function f_prefacturas_listar() from public, anon, authenticated;
revoke all on function f_prefactura_detalle(bigint) from public, anon, authenticated;
revoke all on function f_prefactura_emitir(jsonb) from public, anon, authenticated;
revoke all on function f_prefactura_estado(jsonb) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m text := E'  when ''api_logError'' then';
begin
  if d like '%api_prefacturaEmitir%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador no único'; end if;
  d := replace(d, m, E'  when ''api_prefacturas'' then perform auth(a ->> 0); return f_prefacturas_listar();\n'
    || E'  when ''api_prefacturaCalcular'' then perform auth(a ->> 0); return f_fact_calcular(nullif(a -> 1 ->> ''cliente_id'', '''')::bigint, nullif(a -> 1 ->> ''desde'', '''')::date, nullif(a -> 1 ->> ''hasta'', '''')::date);\n'
    || E'  when ''api_prefacturaEmitir'' then perform auth(a ->> 0); return f_prefactura_emitir(coalesce(a -> 1, ''{}''));\n'
    || E'  when ''api_prefacturaDetalle'' then perform auth(a ->> 0); return f_prefactura_detalle((a ->> 1)::bigint);\n'
    || E'  when ''api_prefacturaEstado'' then perform auth(a ->> 0); return f_prefactura_estado(coalesce(a -> 1, ''{}''));\n' || m);
  execute d;
end $$;
