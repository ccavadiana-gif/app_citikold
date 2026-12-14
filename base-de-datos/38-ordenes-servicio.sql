-- 38 · Órdenes de servicio y órdenes de compra (OC) del cliente (etapa 3 del TMS). Solo administrador.
-- REQUIERE haber ejecutado antes 36-clientes-tarifas.sql (usa las tablas clientes y tarifas). El 37 no es necesario.
-- - ordenes_servicio: un pedido de un cliente (servicio/ruta, cantidad de viajes, valor unitario, fechas, estado, notas).
--   El valor unitario se copia de la tarifa vigente al crear la orden y se puede ajustar; el total = cantidad × valor unitario.
-- - ordenes_compra: la OC que el cliente envía (número, fecha, valor, cantidad opcional, PDF opcional).
--   Una OC puede cubrir varias órdenes de servicio; cada orden de servicio apunta a una sola OC (o a ninguna).
-- - Los viajes NO se tocan ni se vinculan uno por uno: el avance se calcula solo, contando los viajes FINALIZADOS del cliente
--   (viajes.operacion) entre las fechas de la orden y, si la orden trae origen/destino, solo los de esa ruta.
--   Por eso el flujo de los choferes, la conciliación y cliente.html no cambian.
-- - Avisos (calculados en la consulta, nada se guarda): orden sin OC, valor o cantidad de la OC distinta a la suma de sus
--   órdenes, OC sin orden, orden vencida (pasó la fecha límite y faltan viajes), orden completa.
-- - Dos órdenes abiertas del mismo cliente y la misma ruta no pueden cruzar fechas (así un viaje no se cuenta dos veces).
-- Idempotente. Deshacer: 38-ordenes-servicio-rollback.sql

do $$ begin
  if to_regclass('public.clientes') is null or to_regclass('public.tarifas') is null then
    raise exception 'Primero ejecuta 36-clientes-tarifas.sql (clientes y tarifas).';
  end if;
end $$;

create table if not exists ordenes_compra (
  id         bigint generated always as identity primary key,
  cliente_id bigint not null references clientes (id),
  numero     text not null,                       -- número de la OC como lo escribe el cliente
  fecha      date,
  valor      numeric(12,2) check (valor is null or valor >= 0),
  cantidad   integer check (cantidad is null or cantidad > 0),   -- contenedores/viajes que ampara (opcional)
  nota       text not null default '',
  creado     timestamptz not null default now()
);
create unique index if not exists ordenes_compra_uq on ordenes_compra (cliente_id, upper(numero));

create table if not exists ordenes_compra_archivos (
  oc_id  bigint primary key references ordenes_compra (id) on delete cascade,
  nombre text not null default 'oc.pdf',
  tam    integer not null,
  datos  bytea not null,
  subido timestamptz not null default now(),
  por    text not null default ''
);

create table if not exists ordenes_servicio (
  id           bigint generated always as identity primary key,
  numero       text not null default '',          -- OS-0001, se asigna al crear
  cliente_id   bigint not null references clientes (id),
  tarifa_id    bigint references tarifas (id) on delete set null,
  servicio     text not null,
  origen       text not null default '',
  destino      text not null default '',
  unidad_cobro text not null default 'Viaje',
  valor_unit   numeric(12,2) not null default 0 check (valor_unit >= 0),
  cantidad     integer not null check (cantidad > 0),
  fecha_inicio date not null,
  fecha_fin    date not null,
  estado       text not null default 'Abierta' check (estado in ('Abierta','Cerrada','Cancelada')),
  oc_id        bigint references ordenes_compra (id) on delete set null,
  nota         text not null default '',
  creado       timestamptz not null default now(),
  por          text not null default '',
  check (fecha_fin >= fecha_inicio)
);
create unique index if not exists ordenes_servicio_numero on ordenes_servicio (numero);
create index if not exists ordenes_servicio_cliente on ordenes_servicio (cliente_id, fecha_inicio);
create index if not exists ordenes_servicio_oc on ordenes_servicio (oc_id);

alter table ordenes_compra enable row level security;
alter table ordenes_compra_archivos enable row level security;
alter table ordenes_servicio enable row level security;
revoke all on ordenes_compra, ordenes_compra_archivos, ordenes_servicio from public, anon, authenticated;

-- Viajes finalizados que cuentan para una orden (cliente, fechas de Ecuador y ruta si la orden la trae)
create or replace function f_orden_avance(p_cliente text, p_inicio date, p_fin date, p_origen text, p_destino text) returns integer
language sql stable as $$
  select count(*)::int from viajes v
   where v.estado = 'finalizado' and upper(btrim(v.operacion)) = upper(btrim(p_cliente))
     and (v.creado at time zone 'America/Guayaquil')::date between p_inicio and p_fin
     and (btrim(p_origen) = '' or upper(btrim(v.origen)) = upper(btrim(p_origen)))
     and (btrim(p_destino) = '' or upper(btrim(v.destino)) = upper(btrim(p_destino)))
$$;

create or replace function f_ordenes_listar() returns jsonb language sql stable as $$
  with hoy as (select (now() at time zone 'America/Guayaquil')::date as d),
  sumas as (                                        -- lo que suman las órdenes (no canceladas) de cada OC
    select oc_id, count(*)::int n, sum(cantidad)::int cant, sum(cantidad * valor_unit) val
      from ordenes_servicio where oc_id is not null and estado <> 'Cancelada' group by oc_id),
  ord as (
    select o.*, c.nombre as cliente, f_orden_avance(c.nombre, o.fecha_inicio, o.fecha_fin, o.origen, o.destino) as avance
      from ordenes_servicio o join clientes c on c.id = o.cliente_id)
  select jsonb_build_object(
    'hoy', (select d::text from hoy),
    'clientes', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nombre', nombre, 'activo', activo) order by activo desc, id) from clientes), '[]'::jsonb),
    'tarifas', coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'cliente_id', t.cliente_id, 'servicio', t.servicio, 'origen', t.origen,
        'destino', t.destino, 'unidad_cobro', t.unidad_cobro, 'valor', t.valor, 'desde', t.vigente_desde::text, 'hasta', t.vigente_hasta::text)
        order by t.cliente_id, lower(t.servicio), t.vigente_desde desc)
        from tarifas t, hoy where t.activo and (t.vigente_hasta is null or t.vigente_hasta >= hoy.d)), '[]'::jsonb),
    'ordenes', coalesce((select jsonb_agg(jsonb_build_object(
        'id', o.id, 'numero', o.numero, 'cliente_id', o.cliente_id, 'cliente', o.cliente, 'tarifa_id', o.tarifa_id, 'servicio', o.servicio,
        'origen', o.origen, 'destino', o.destino, 'unidad_cobro', o.unidad_cobro, 'valor_unit', o.valor_unit, 'cantidad', o.cantidad,
        'total', round(o.cantidad * o.valor_unit, 2), 'desde', o.fecha_inicio::text, 'hasta', o.fecha_fin::text, 'estado', o.estado,
        'oc_id', o.oc_id, 'oc_numero', oc.numero, 'nota', o.nota, 'avance', o.avance, 'pendientes', greatest(0, o.cantidad - o.avance),
        'completa', o.avance >= o.cantidad,
        'vencida', o.estado = 'Abierta' and o.fecha_fin < (select d from hoy) and o.avance < o.cantidad,
        'sin_oc', o.estado <> 'Cancelada' and o.oc_id is null,
        'oc_valor_dif', o.estado <> 'Cancelada' and oc.valor is not null and s.val is not null and abs(oc.valor - s.val) > 0.009,
        'oc_cant_dif', o.estado <> 'Cancelada' and oc.cantidad is not null and s.cant is not null and oc.cantidad <> s.cant)
        order by (o.estado = 'Abierta') desc, o.fecha_fin, o.id)
        from ord o left join ordenes_compra oc on oc.id = o.oc_id left join sumas s on s.oc_id = o.oc_id), '[]'::jsonb),
    'ocs', coalesce((select jsonb_agg(jsonb_build_object(
        'id', oc.id, 'cliente_id', oc.cliente_id, 'cliente', c.nombre, 'numero', oc.numero, 'fecha', oc.fecha::text, 'valor', oc.valor,
        'cantidad', oc.cantidad, 'nota', oc.nota, 'ordenes', coalesce(s.n, 0), 'ord_cant', coalesce(s.cant, 0), 'ord_valor', coalesce(s.val, 0),
        'archivo', a.oc_id is not null, 'archivo_tam', a.tam, 'archivo_nombre', a.nombre,
        'match', case when coalesce(s.n, 0) = 0 then 'sin_orden'
                      when oc.valor is not null and abs(oc.valor - s.val) > 0.009 then 'valor'
                      when oc.cantidad is not null and oc.cantidad <> s.cant then 'cantidad'
                      else 'ok' end)
        order by oc.fecha desc nulls last, oc.id desc)
        from ordenes_compra oc join clientes c on c.id = oc.cliente_id
        left join sumas s on s.oc_id = oc.id left join ordenes_compra_archivos a on a.oc_id = oc.id), '[]'::jsonb))
$$;

create or replace function f_orden_guardar(a jsonb) returns jsonb language plpgsql as $$
declare
  id_ bigint := nullif(a ->> 'id', '')::bigint; o ordenes_servicio; c clientes; oc ordenes_compra; t tarifas; otra ordenes_servicio;
  serv text := btrim(coalesce(a ->> 'servicio', '')); org text := btrim(coalesce(a ->> 'origen', '')); des text := btrim(coalesce(a ->> 'destino', ''));
  uni text := coalesce(nullif(btrim(a ->> 'unidad_cobro'), ''), 'Viaje'); est text := coalesce(nullif(a ->> 'estado', ''), 'Abierta');
  val numeric; cant integer; d1 date; d2 date; oc_ bigint := nullif(a ->> 'oc_id', '')::bigint; tar_ bigint := nullif(a ->> 'tarifa_id', '')::bigint;
  num text;
begin
  select * into c from clientes where id = nullif(a ->> 'cliente_id', '')::bigint;
  if c.id is null then perform e('Elige el cliente.'); end if;
  if id_ is not null then
    select * into o from ordenes_servicio where id = id_;
    if o.id is null then perform e('La orden ya no existe. Actualiza la pantalla.'); end if;
  end if;
  if length(serv) < 2 or length(serv) > 100 then perform e('Escribe el servicio o la ruta (2 a 100 letras).'); end if;
  if uni not in ('Viaje','Hora','Día','Contenedor','Mes','Otro') then perform e('Elige la unidad de cobro.'); end if;
  if est not in ('Abierta','Cerrada','Cancelada') then perform e('Estado no válido.'); end if;
  begin val := round(coalesce(nullif(a ->> 'valor_unit', ''), '0')::numeric, 2); exception when others then val := null; end;
  if val is null or val < 0 or val > 9999999 then perform e('El valor por unidad no es válido.'); end if;
  begin cant := (a ->> 'cantidad')::integer; exception when others then cant := null; end;
  if cant is null or cant < 1 or cant > 100000 then perform e('Escribe cuántos contenedores o viajes pide el cliente (1 o más).'); end if;
  begin d1 := (a ->> 'desde')::date; exception when others then d1 := null; end;
  begin d2 := (a ->> 'hasta')::date; exception when others then d2 := null; end;
  if d1 is null or d2 is null then perform e('Escribe la fecha de inicio y la fecha límite.'); end if;
  if d2 < d1 then perform e('La fecha límite no puede ser anterior a la de inicio.'); end if;
  if tar_ is not null then select * into t from tarifas where id = tar_ and cliente_id = c.id; if t.id is null then tar_ := null; end if; end if;
  if oc_ is not null then
    select * into oc from ordenes_compra where id = oc_;
    if oc.id is null then perform e('La OC ya no existe. Actualiza la pantalla.'); end if;
    if oc.cliente_id <> c.id then perform e('Esa OC es de otro cliente.'); end if;
  end if;
  if est = 'Abierta' then                           -- un viaje no puede contar para dos órdenes abiertas a la vez
    select * into otra from ordenes_servicio x
     where x.cliente_id = c.id and x.estado = 'Abierta' and x.id is distinct from id_
       and lower(x.origen) = lower(org) and lower(x.destino) = lower(des)
       and daterange(x.fecha_inicio, x.fecha_fin, '[]') && daterange(d1, d2, '[]') limit 1;
    if otra.id is not null then
      perform e('La orden ' || otra.numero || ' del mismo cliente y ruta cruza esas fechas (' || to_char(otra.fecha_inicio, 'DD/MM/YYYY') || ' a '
        || to_char(otra.fecha_fin, 'DD/MM/YYYY') || '). Ajusta las fechas o ciérrala antes.');
    end if;
  end if;
  if id_ is null then
    insert into ordenes_servicio (cliente_id, tarifa_id, servicio, origen, destino, unidad_cobro, valor_unit, cantidad, fecha_inicio, fecha_fin, estado, oc_id, nota, por)
    values (c.id, tar_, serv, org, des, uni, val, cant, d1, d2, est, oc_, left(btrim(coalesce(a ->> 'nota', '')), 300), actor())
    returning id into id_;
    num := 'OS-' || lpad(id_::text, 4, '0');
    update ordenes_servicio set numero = num where id = id_;
    perform audit('ordenes', 'nueva orden ' || num || ' · ' || c.nombre || ' · ' || cant || ' × ' || serv);
  else
    update ordenes_servicio set cliente_id = c.id, tarifa_id = tar_, servicio = serv, origen = org, destino = des, unidad_cobro = uni, valor_unit = val,
      cantidad = cant, fecha_inicio = d1, fecha_fin = d2, estado = est, oc_id = oc_, nota = left(btrim(coalesce(a ->> 'nota', '')), 300) where id = id_;
    perform audit('ordenes', 'orden ' || o.numero || ' editada · ' || c.nombre || case when est <> o.estado then ' · ' || est else '' end);
  end if;
  return f_ordenes_listar();
end $$;

create or replace function f_orden_eliminar(a jsonb) returns jsonb language plpgsql as $$
declare o ordenes_servicio;
begin
  select * into o from ordenes_servicio where id = nullif(a ->> 'id', '')::bigint;
  if o.id is null then perform e('La orden ya no existe. Actualiza la pantalla.'); end if;
  delete from ordenes_servicio where id = o.id;
  perform audit('ordenes', 'orden eliminada ' || o.numero);
  return f_ordenes_listar();
end $$;

create or replace function f_oc_guardar(a jsonb) returns jsonb language plpgsql as $$
declare
  id_ bigint := nullif(a ->> 'id', '')::bigint; c clientes; num text := left(btrim(coalesce(a ->> 'numero', '')), 40);
  val numeric; cant integer; f date;
begin
  select * into c from clientes where id = nullif(a ->> 'cliente_id', '')::bigint;
  if c.id is null then perform e('Elige el cliente de la OC.'); end if;
  if length(num) < 1 then perform e('Escribe el número de la OC tal como viene del cliente.'); end if;
  if id_ is not null and not exists (select 1 from ordenes_compra where id = id_) then perform e('La OC ya no existe. Actualiza la pantalla.'); end if;
  if id_ is not null and exists (select 1 from ordenes_servicio where oc_id = id_ and cliente_id <> c.id) then
    perform e('Esta OC ya está ligada a órdenes de otro cliente. Desliga las órdenes primero.');
  end if;
  if exists (select 1 from ordenes_compra where cliente_id = c.id and upper(numero) = upper(num) and id is distinct from id_) then
    perform e('Ya registraste una OC ' || num || ' de ' || c.nombre || '.');
  end if;
  begin val := nullif(btrim(coalesce(a ->> 'valor', '')), '')::numeric; exception when others then perform e('El valor de la OC no es válido.'); end;
  if val is not null then val := round(val, 2); if val < 0 or val > 99999999 then perform e('El valor de la OC no es válido.'); end if; end if;
  begin cant := nullif(btrim(coalesce(a ->> 'cantidad', '')), '')::integer; exception when others then perform e('La cantidad de la OC no es válida.'); end;
  if cant is not null and (cant < 1 or cant > 100000) then perform e('La cantidad de la OC no es válida.'); end if;
  begin f := nullif(btrim(coalesce(a ->> 'fecha', '')), '')::date; exception when others then perform e('La fecha de la OC no es válida.'); end;
  if id_ is null then
    insert into ordenes_compra (cliente_id, numero, fecha, valor, cantidad, nota) values (c.id, num, f, val, cant, left(btrim(coalesce(a ->> 'nota', '')), 300));
    perform audit('ordenes', 'nueva OC ' || num || ' · ' || c.nombre);
  else
    update ordenes_compra set cliente_id = c.id, numero = num, fecha = f, valor = val, cantidad = cant, nota = left(btrim(coalesce(a ->> 'nota', '')), 300) where id = id_;
    perform audit('ordenes', 'OC ' || num || ' editada · ' || c.nombre);
  end if;
  return f_ordenes_listar();
end $$;

create or replace function f_oc_eliminar(a jsonb) returns jsonb language plpgsql as $$
declare oc ordenes_compra;
begin
  select * into oc from ordenes_compra where id = nullif(a ->> 'id', '')::bigint;
  if oc.id is null then perform e('La OC ya no existe. Actualiza la pantalla.'); end if;
  delete from ordenes_compra where id = oc.id;       -- las órdenes de servicio quedan sin OC; el PDF se borra en cascada
  perform audit('ordenes', 'OC eliminada ' || oc.numero);
  return f_ordenes_listar();
end $$;

create or replace function f_oc_archivo_guardar(p_id bigint, p_nombre text, p_b64 text) returns jsonb language plpgsql as $$
declare oc ordenes_compra; bin bytea; nm text := left(regexp_replace(btrim(coalesce(p_nombre, '')), '[^A-Za-z0-9._ -]', '_', 'g'), 80);
begin
  select * into oc from ordenes_compra where id = p_id;
  if oc.id is null then perform e('La OC ya no existe. Actualiza la pantalla.'); end if;
  if coalesce(p_b64, '') = '' or length(p_b64) > 4300000 then perform e('El archivo es demasiado grande (máximo 3 MB). Toma la foto con menos resolución.'); end if;
  begin bin := decode(p_b64, 'base64'); exception when others then perform e('El archivo no se pudo leer. Intenta de nuevo.'); end;
  if octet_length(bin) > 3145728 then perform e('El archivo es demasiado grande (máximo 3 MB).'); end if;
  if encode(substring(bin from 1 for 5), 'escape') <> '%PDF-' then perform e('El archivo no es un PDF válido.'); end if;
  if nm = '' then nm := 'oc.pdf'; end if;
  if lower(nm) !~ '\.pdf$' then nm := nm || '.pdf'; end if;
  insert into ordenes_compra_archivos (oc_id, nombre, tam, datos, por) values (p_id, nm, octet_length(bin), bin, actor())
  on conflict (oc_id) do update set nombre = excluded.nombre, tam = excluded.tam, datos = excluded.datos, subido = now(), por = excluded.por;
  perform audit('ordenes', 'PDF de la OC ' || oc.numero || ' · ' || (octet_length(bin) / 1024) || ' KB');
  return f_ordenes_listar();
end $$;

create or replace function f_oc_archivo_leer(p_id bigint) returns jsonb language plpgsql stable as $$
declare a ordenes_compra_archivos;
begin
  select * into a from ordenes_compra_archivos where oc_id = p_id;
  if a.oc_id is null then perform e('Esta OC no tiene archivo.'); end if;
  return jsonb_build_object('nombre', a.nombre, 'b64', encode(a.datos, 'base64'));
end $$;

create or replace function f_oc_archivo_borrar(p_id bigint) returns jsonb language plpgsql as $$
begin
  delete from ordenes_compra_archivos where oc_id = p_id;
  perform audit('ordenes', 'PDF de OC quitado · ' || p_id);
  return f_ordenes_listar();
end $$;

revoke all on function f_orden_avance(text, date, date, text, text) from public, anon, authenticated;
revoke all on function f_ordenes_listar() from public, anon, authenticated;
revoke all on function f_orden_guardar(jsonb) from public, anon, authenticated;
revoke all on function f_orden_eliminar(jsonb) from public, anon, authenticated;
revoke all on function f_oc_guardar(jsonb) from public, anon, authenticated;
revoke all on function f_oc_eliminar(jsonb) from public, anon, authenticated;
revoke all on function f_oc_archivo_guardar(bigint, text, text) from public, anon, authenticated;
revoke all on function f_oc_archivo_leer(bigint) from public, anon, authenticated;
revoke all on function f_oc_archivo_borrar(bigint) from public, anon, authenticated;

do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m text := E'  when ''api_logError'' then';
begin
  if d like '%api_ordenGuardar%' then return; end if;
  if (length(d) - length(replace(d, m, ''))) <> length(m) then raise exception 'marcador no único'; end if;
  d := replace(d, m, E'  when ''api_ordenes'' then perform auth(a ->> 0); return f_ordenes_listar();\n'
    || E'  when ''api_ordenGuardar'' then perform auth(a ->> 0); return f_orden_guardar(coalesce(a -> 1, ''{}''));\n'
    || E'  when ''api_ordenEliminar'' then perform auth(a ->> 0); return f_orden_eliminar(coalesce(a -> 1, ''{}''));\n'
    || E'  when ''api_ocGuardar'' then perform auth(a ->> 0); return f_oc_guardar(coalesce(a -> 1, ''{}''));\n'
    || E'  when ''api_ocEliminar'' then perform auth(a ->> 0); return f_oc_eliminar(coalesce(a -> 1, ''{}''));\n'
    || E'  when ''api_ocArchivoGuardar'' then perform auth(a ->> 0); return f_oc_archivo_guardar((a ->> 1)::bigint, a ->> 2, a ->> 3);\n'
    || E'  when ''api_ocArchivo'' then perform auth(a ->> 0); return f_oc_archivo_leer((a ->> 1)::bigint);\n'
    || E'  when ''api_ocArchivoBorrar'' then perform auth(a ->> 0); return f_oc_archivo_borrar((a ->> 1)::bigint);\n' || m);
  execute d;
end $$;
