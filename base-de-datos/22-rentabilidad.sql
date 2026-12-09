-- Módulo «Control de gastos y rentabilidad diaria» (solo administrador).
-- Se puede ejecutar más de una vez. Es aditivo: crea tablas y funciones nuevas, agrega columnas con valor por defecto
-- a `mantenimiento` y suma líneas a `api_core`. No cambia ni borra datos existentes.
--
-- Idea: el proyecto tiene asignadas ~15 unidades, pero casi siempre trabajan 5 (la semana pasada 10) y las demás están en otros
-- proyectos. Por eso el costo se carga POR UNIDAD y SOLO los días y turnos en que la unidad trabaja en el proyecto:
--   · Costos propios de la unidad (depreciación/alquiler, seguro, permisos, GPS, admin, provisión de mantenimiento):
--     costo mensual ÷ días operativos, solo los días en que la unidad tuvo actividad en el proyecto.
--   · Nómina: costo de un chofer por turno (sueldo + variable + KPI + recargo + beneficios de ley ÷ turnos al mes),
--     solo en los turnos en que la unidad trabajó.
--   · Variables del día: combustible, llantas, viáticos, otros (los cargas por placa y turno).
-- Ingresos: movimientos pagados × (tarifa por hora ÷ mov por hora) = × $11,50, con tope de 2 mov por placa y hora.
-- Día operativo = el mismo de la conciliación: día de (t6 − 7 horas), hora de Guayaquil.

-- ---------------------------------------------------------------------------------------------
-- 1. Parámetros (config.datos -> 'rentab'; lo que ya exista se respeta)
-- ---------------------------------------------------------------------------------------------
update config
   set datos = jsonb_set(datos, '{rentab}',
         jsonb_build_object(
           'proyectos', jsonb_build_array('TPG'),
           'diasOperativos', 26,       -- lunes a sábado
           'horasProdTurno', 11,       -- horas productivas máximas por turno (11 h × $23 = $253)
           'margenAlertaPct', 10,      -- bajo este margen el turno sale en amarillo
           'iessPatronalPct', 11.15,
           'decimoTerceroPct', 8.33,   -- 1/12 de lo aportable
           'decimoCuarto', 1,          -- 1 = SBU/12 por chofer; 0 = no aplicar
           'fondoReservaPct', 8.33,
           'vacacionesPct', 4.17,
           'sbu', jsonb_build_object('2026', 482, '2027', 500)
         ) || coalesce(datos -> 'rentab', '{}'::jsonb), true)
 where id = 1;

-- ---------------------------------------------------------------------------------------------
-- 2. Tablas
-- ---------------------------------------------------------------------------------------------
-- Nómina estándar de un chofer, por mes (rige hasta que se ingrese uno más nuevo).
create table if not exists costos_nomina (
  mes              date primary key check (mes = date_trunc('month', mes)::date),
  sueldo_base      numeric not null default 0 check (sueldo_base between 0 and 100000),
  variable_usd     numeric not null default 0 check (variable_usd between 0 and 100000),
  bono_kpi         numeric not null default 0 check (bono_kpi between 0 and 100000),
  recargo_nocturno numeric not null default 0 check (recargo_nocturno between 0 and 100000),
  turnos_mes       numeric not null default 26 check (turnos_mes between 1 and 62),   -- turnos que trabaja un chofer al mes
  nota             text not null default '',
  actualizado      timestamptz not null default now(),
  por              text not null default ''
);

-- Costos mensuales propios de cada unidad. placa = '*' es el costo estándar de toda unidad; una fila con la placa lo reemplaza.
create table if not exists costos_fijos_unidad (
  id                    text primary key default nuevo_id(),
  placa                 text not null,
  mes                   date not null check (mes = date_trunc('month', mes)::date),
  depreciacion_alquiler numeric not null default 0 check (depreciacion_alquiler between 0 and 100000),
  seguros               numeric not null default 0 check (seguros between 0 and 100000),
  permisos_portuarios   numeric not null default 0 check (permisos_portuarios between 0 and 100000),
  gps                   numeric not null default 0 check (gps between 0 and 100000),
  admin_prorrateado     numeric not null default 0 check (admin_prorrateado between 0 and 100000),
  prov_mant_mensual     numeric not null default 0 check (prov_mant_mensual between 0 and 100000),  -- provisión de mantenimiento
  dias_operativos       numeric check (dias_operativos is null or dias_operativos between 1 and 31),
  nota                  text not null default '',
  actualizado           timestamptz not null default now(),
  por                   text not null default ''
);
create unique index if not exists costos_fijos_unidad_uq on costos_fijos_unidad (upper(trim(placa)), mes);

-- Gastos variables del día por placa y turno.
create table if not exists gastos_diarios_unidad (
  id                 text primary key default nuevo_id(),
  fecha              date not null,
  turno              text not null check (turno in ('Diurno', 'Nocturno')),
  placa              text not null,
  galones            numeric check (galones is null or galones between 0 and 2000),
  combustible_usd    numeric not null default 0 check (combustible_usd between 0 and 100000),
  llantas_usd        numeric not null default 0 check (llantas_usd between 0 and 100000),
  viaticos_usd       numeric not null default 0 check (viaticos_usd between 0 and 100000),
  otros_usd          numeric not null default 0 check (otros_usd between 0 and 100000),
  mant_provision_usd numeric check (mant_provision_usd is null or mant_provision_usd between 0 and 100000),
  nota               text not null default '',
  actualizado        timestamptz not null default now(),
  por                text not null default '',
  unique (fecha, turno, placa)
);

-- Historial real de mantenimiento con costo (ayuda a fijar la provisión diaria).
create table if not exists mantenimiento_gastos (
  id                 text primary key default nuevo_id(),
  fecha              date not null,
  placa              text not null,
  tipo_mantenimiento text not null check (tipo_mantenimiento in ('preventivo', 'correctivo')),
  descripcion        text not null default '',
  proveedor          text not null default '',
  costo_usd          numeric not null check (costo_usd >= 0 and costo_usd <= 1000000),
  creado             timestamptz not null default now(),
  por                text not null default ''
);
create index if not exists mantenimiento_gastos_fecha_ix on mantenimiento_gastos (fecha);

-- `mantenimiento` hoy es el plan por placa (tarea cada X km/horas). Se le agregan costo y tipo, sin tocar lo existente.
alter table mantenimiento add column if not exists costo_usd numeric;
alter table mantenimiento add column if not exists tipo_mantenimiento text not null default 'preventivo';
do $$ begin
  alter table mantenimiento add constraint mantenimiento_costo_ok check (costo_usd is null or costo_usd >= 0);
exception when duplicate_object then null; end $$;
do $$ begin
  alter table mantenimiento add constraint mantenimiento_tipo_ok check (tipo_mantenimiento in ('preventivo', 'correctivo'));
exception when duplicate_object then null; end $$;

-- Como el resto de las tablas: nadie las lee directo, todo pasa por api().
alter table costos_nomina         enable row level security;
alter table costos_fijos_unidad   enable row level security;
alter table gastos_diarios_unidad enable row level security;
alter table mantenimiento_gastos  enable row level security;
revoke all on costos_nomina, costos_fijos_unidad, gastos_diarios_unidad, mantenimiento_gastos from anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- 3. Ayudas de cálculo
-- ---------------------------------------------------------------------------------------------
create or replace function rentab_p(k text) returns numeric language sql stable as
$$ select (datos -> 'rentab' ->> k)::numeric from config where id = 1 $$;

-- Salario básico unificado vigente en el año (el más reciente igual o anterior; 482 si no hay).
create or replace function rentab_sbu(p_anio int) returns numeric language sql stable as $$
  select coalesce((select e.value::numeric
                     from config c, jsonb_each_text(coalesce(c.datos -> 'rentab' -> 'sbu', '{}'::jsonb)) e
                    where c.id = 1 and e.key ~ '^[0-9]{4}$' and e.key::int <= p_anio
                    order by e.key::int desc limit 1), 482) $$;

create or replace function rentab_turno(t text, ts timestamptz) returns text language sql stable as
$$ select case when t in ('Diurno', 'Nocturno') then t else turno_de(ts) end $$;

-- Costos propios de una unidad en un mes: la fila más reciente (de la placa o la estándar '*') igual o anterior al mes.
create or replace function rentab_fijo(p_placa text, p_mes date) returns jsonb language plpgsql stable as $$
declare f costos_fijos_unidad; tot numeric; dias numeric;
begin
  select * into f from costos_fijos_unidad
   where (upper(trim(placa)) = upper(trim(p_placa)) or placa = '*') and mes <= p_mes
   order by mes desc, (placa = '*') limit 1;
  if f.id is null then return null; end if;
  tot := f.depreciacion_alquiler + f.seguros + f.permisos_portuarios + f.gps + f.admin_prorrateado;
  dias := coalesce(f.dias_operativos, rentab_p('diasOperativos'), 26);
  return jsonb_build_object('desde', f.mes::text, 'estandar', f.placa = '*', 'total', round(tot, 2), 'dias', dias,
    'fijo_dia', round(tot / dias, 4), 'prov_mant_mes', f.prov_mant_mensual, 'prov_mant_dia', round(f.prov_mant_mensual / dias, 4));
end $$;

-- Costo de un chofer por turno en un mes (nómina + beneficios de ley ÷ turnos al mes).
create or replace function rentab_nomina(p_mes date) returns jsonb language plpgsql stable as $$
declare n costos_nomina; apo numeric; ben numeric; men numeric; sbu numeric;
        iess numeric := coalesce(rentab_p('iessPatronalPct'), 11.15); d13 numeric := coalesce(rentab_p('decimoTerceroPct'), 8.33);
        d14 numeric := coalesce(rentab_p('decimoCuarto'), 1); fr numeric := coalesce(rentab_p('fondoReservaPct'), 8.33);
        vac numeric := coalesce(rentab_p('vacacionesPct'), 4.17);
begin
  select * into n from costos_nomina where mes <= p_mes order by mes desc limit 1;
  if n.mes is null then return null; end if;
  sbu := rentab_sbu(extract(year from p_mes)::int);
  apo := n.sueldo_base + n.variable_usd + n.bono_kpi + n.recargo_nocturno;      -- base de los beneficios de ley
  ben := apo * (iess + d13 + fr + vac) / 100 + d14 * sbu / 12;
  men := apo + ben;
  return jsonb_build_object('desde', n.mes::text, 'aportable', round(apo, 2), 'beneficios', round(ben, 2), 'mensual', round(men, 2),
    'turnos_mes', n.turnos_mes, 'turno', round(men / n.turnos_mes, 4), 'sbu', sbu);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4. Tablero: una fila por día × turno × unidad (solo donde la unidad tuvo actividad en el proyecto)
-- ---------------------------------------------------------------------------------------------
create or replace function f_rentab(p_desde date, p_hasta date) returns jsonb language plpgsql stable
set search_path to 'public', 'extensions' as $$
declare
  tarifa numeric := coalesce((select (datos -> 'tpg' ->> 'tarifaHora')::numeric from config where id = 1), 23);
  mh numeric := coalesce((select (datos -> 'tpg' ->> 'minMovHora')::numeric from config where id = 1), 2);
  pm numeric;
  hprod numeric := coalesce(rentab_p('horasProdTurno'), 11);
  malerta numeric := coalesce(rentab_p('margenAlertaPct'), 10);
  proys text[] := array(select jsonb_array_elements_text(datos -> 'rentab' -> 'proyectos') from config where id = 1);
  ini timestamptz;
  res jsonb;
begin
  if p_desde is null or p_hasta is null or p_hasta < p_desde then perform e('Elige un rango de fechas válido.'); end if;
  if p_hasta - p_desde > 92 then perform e('Elige un rango de máximo 3 meses.'); end if;
  if mh <= 0 then mh := 2; end if;
  if cardinality(proys) = 0 then proys := array['TPG']; end if;
  pm := case when tarifa > 0 then tarifa / mh else 11.5 end;
  ini := (p_desde::text || ' 00:00:00-05')::timestamptz - interval '2 days';

  with
  mv0 as (
    select trim(v.placa) placa, rentab_turno(v.turno, v.t6) turno, dia_ec(v.t6 - interval '7 hours') dia,
           date_trunc('hour', v.t6 at time zone 'America/Guayaquil') hr, v.t6
      from viajes v
     where v.creado >= ini and v.proyecto = any (proys) and v.estado = 'finalizado' and v.t6 is not null
       and dia_ec(v.t6 - interval '7 hours') between p_desde and p_hasta),
  mv as (select m.*, row_number() over (partition by m.placa, m.hr order by m.t6) rn from mv0 m),
  mov_a as (
    select placa, dia, turno, count(*) mov, count(*) filter (where rn <= mh) mov_pag, count(*) filter (where rn > mh) mov_exc,
           count(distinct hr) h_mov
      from mv group by 1, 2, 3),
  jo as (
    select trim(j.placa) placa, dia_ec(j.inicio - interval '7 hours') dia, rentab_turno(j.turno, j.inicio) turno,
           least(greatest(extract(epoch from coalesce(j.fin, now()) - j.inicio) / 3600, 0), hprod) h
      from jornadas j
     where j.inicio >= ini and j.proyecto = any (proys) and j.placa <> ''
       and dia_ec(j.inicio - interval '7 hours') between p_desde and p_hasta),
  jor_a as (select placa, dia, turno, sum(h) horas, count(*) jornadas from jo group by 1, 2, 3),
  pa as (
    select trim(p.placa) placa, dia_ec(p.inicio - interval '7 hours') dia, rentab_turno(p.turno, p.inicio) turno, p.motivo,
           least(greatest(extract(epoch from coalesce(p.fin, now()) - p.inicio) / 3600, 0), hprod) h
      from paradas p
     where p.inicio >= ini and p.proyecto = any (proys) and p.placa <> ''
       and dia_ec(p.inicio - interval '7 hours') between p_desde and p_hasta),
  par_a as (select placa, dia, turno, sum(h) h_par from pa group by 1, 2, 3),
  par_m as (select motivo, sum(h) h, count(*) n from pa group by 1),
  gas_a as (
    select trim(g.placa) placa, g.fecha dia, g.turno, sum(g.galones) gal, sum(g.combustible_usd) comb, sum(g.llantas_usd) llan,
           sum(g.viaticos_usd) viat, sum(g.otros_usd) otros, sum(g.mant_provision_usd) mant_man, count(*) n_g
      from gastos_diarios_unidad g where g.fecha between p_desde and p_hasta group by 1, 2, 3),
  act0 as (
    select placa, dia, turno from mov_a union select placa, dia, turno from jor_a
    union select placa, dia, turno from par_a union select placa, dia, turno from gas_a),
  act as (select a.*, count(*) over (partition by upper(a.placa), a.dia) n_t from act0 a),   -- turnos que usó la unidad ese día
  meses as (select distinct date_trunc('month', dia)::date mes from act),
  nx as (select mes, rentab_nomina(mes) nm from meses),
  fx as (select distinct upper(a.placa) up, date_trunc('month', a.dia)::date mes, rentab_fijo(a.placa, date_trunc('month', a.dia)::date) f from act a),
  r0 as (
    select a.placa, a.dia, a.turno, a.n_t,
           coalesce(m.mov, 0) mov, coalesce(m.mov_pag, 0) mov_pag, coalesce(m.mov_exc, 0) mov_exc, coalesce(m.h_mov, 0) h_mov,
           coalesce(j.horas, 0) horas, coalesce(j.jornadas, 0) jornadas, coalesce(p.h_par, 0) h_par,
           coalesce(g.gal, 0) gal, coalesce(g.comb, 0) comb, coalesce(g.llan, 0) llan, coalesce(g.viat, 0) viat,
           coalesce(g.otros, 0) otros, g.mant_man, coalesce(g.n_g, 0) n_g, x.f, n.nm
      from act a
      left join mov_a m on m.placa = a.placa and m.dia = a.dia and m.turno = a.turno
      left join jor_a j on j.placa = a.placa and j.dia = a.dia and j.turno = a.turno
      left join par_a p on p.placa = a.placa and p.dia = a.dia and p.turno = a.turno
      left join gas_a g on g.placa = a.placa and g.dia = a.dia and g.turno = a.turno
      left join fx x on x.up = upper(a.placa) and x.mes = date_trunc('month', a.dia)::date
      left join nx n on n.mes = date_trunc('month', a.dia)::date),
  r1 as (
    select r0.*, mov_pag * pm fact, horas * tarifa pot, greatest(horas * tarifa - mov_pag * pm, 0) perd,
           coalesce((f ->> 'fijo_dia')::numeric, 0) / n_t fijo_t,
           case when mov > 0 or jornadas > 0 then coalesce((nm ->> 'turno')::numeric, 0) else 0 end nomina_t,
           coalesce(mant_man, coalesce((f ->> 'prov_mant_dia')::numeric, 0) / n_t) mant
      from r0),
  r2 as (
    select r1.*, least(h_par * tarifa, perd) perd_par, perd - least(h_par * tarifa, perd) perd_otros,
           fijo_t + nomina_t + comb + mant + llan + viat + otros costo, case when horas > 0 then mov / horas end prod
      from r1),
  r3 as (
    select r2.*, fact - costo margen, case when fact > 0 then (fact - costo) / fact * 100 end margen_pct,
           ceil((fijo_t + nomina_t + comb) / pm) pe_mov, ceil(costo / pm) pe_tot
      from r2),
  r4 as (
    select r3.*, case
             when n_g = 0 then 'gris'
             when mov_pag < pe_mov then 'rojo'
             when margen_pct is null or margen_pct < malerta or (prod is not null and prod < mh) then 'amarillo'
             else 'verde' end sem
      from r3)
  select jsonb_build_object(
    'param', jsonb_build_object('tarifa', tarifa, 'movHora', mh, 'pm', pm, 'horasProdTurno', hprod,
                                'margenAlertaPct', malerta, 'diasOperativos', rentab_p('diasOperativos')),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'dia', dia::text, 'turno', turno, 'placa', placa,
        'mov', mov, 'mov_pag', mov_pag, 'mov_exc', mov_exc, 'h_mov', h_mov, 'horas', round(horas, 2), 'jornadas', jornadas,
        'prod', round(prod, 3), 'fact', round(fact, 2), 'pot', round(pot, 2), 'perd', round(perd, 2),
        'perd_par', round(perd_par, 2), 'perd_otros', round(perd_otros, 2), 'h_par', round(h_par, 2),
        'fijo', round(fijo_t, 2), 'nomina', round(nomina_t, 2), 'comb', round(comb, 2), 'gal', round(gal, 2),
        'llan', round(llan, 2), 'viat', round(viat, 2), 'otros', round(otros, 2), 'mant', round(mant, 2),
        'costo', round(costo, 2), 'margen', round(margen, 2), 'margen_pct', round(margen_pct, 1),
        'pe_mov', pe_mov, 'pe_tot', pe_tot, 'sem', sem, 'gastos', n_g > 0)
        order by dia desc, placa, turno desc) from r4), '[]'::jsonb),
    'motivos', (select coalesce(jsonb_agg(jsonb_build_object('motivo', motivo, 'horas', round(h, 1), 'n', n, 'usd', round(h * tarifa, 2)) order by h desc), '[]'::jsonb) from par_m),
    'sinCostos', (select coalesce(jsonb_agg(distinct a.placa), '[]'::jsonb) from act a where rentab_fijo(a.placa, date_trunc('month', a.dia)::date) is null),
    'sinNomina', exists (select 1 from meses m where rentab_nomina(m.mes) is null),
    'hoy', ms(now()))
    into res;
  return res;
end $$;

-- Conciliación semanal: lo que calcula la app frente a la hoja de facturación, las facturas y el reporte de TPG.
create or replace function f_rentab_concil(p_desde date, p_hasta date) returns jsonb language plpgsql stable
set search_path to 'public', 'extensions' as $$
declare
  d1 date := date_trunc('week', p_desde)::date; d2 date := date_trunc('week', p_hasta)::date + 6;
  tarifa numeric := coalesce((select (datos -> 'tpg' ->> 'tarifaHora')::numeric from config where id = 1), 23);
  mh numeric := coalesce((select (datos -> 'tpg' ->> 'minMovHora')::numeric from config where id = 1), 2);
  proys text[] := array(select jsonb_array_elements_text(datos -> 'rentab' -> 'proyectos') from config where id = 1);
  pm numeric; res jsonb;
begin
  if mh <= 0 then mh := 2; end if;
  if cardinality(proys) = 0 then proys := array['TPG']; end if;
  pm := case when tarifa > 0 then tarifa / mh else 11.5 end;
  with mv0 as (
    select trim(v.placa) placa, dia_ec(v.t6 - interval '7 hours') dia, date_trunc('hour', v.t6 at time zone 'America/Guayaquil') hr, v.t6
      from viajes v
     where v.creado >= (d1::text || ' 00:00:00-05')::timestamptz - interval '2 days' and v.proyecto = any (proys)
       and v.estado = 'finalizado' and v.t6 is not null and dia_ec(v.t6 - interval '7 hours') between d1 and d2),
  mv as (select m.*, row_number() over (partition by m.placa, m.hr order by m.t6) rn from mv0 m),
  sem as (
    select date_trunc('week', dia)::date lunes, count(*) mov, count(*) filter (where rn <= mh) pag,
           count(*) filter (where rn > mh) exc, count(distinct (placa, hr)) h_mov, count(distinct placa) placas
      from mv group by 1)
  select coalesce(jsonb_agg(jsonb_build_object(
      'semana', extract(week from s.lunes)::int, 'lunes', s.lunes::text, 'mov', s.mov, 'pag', s.pag, 'exc', s.exc,
      'h_mov', s.h_mov, 'placas', s.placas, 'fact', round(s.pag * pm, 2),
      'hoja', (select jsonb_build_object('unidades', f.unidades, 'dias', f.dias, 'horas_con_mov', f.horas_con_mov, 'mov_real', f.mov_real,
                                         'mov_exc', f.mov_exc, 'fact_horas', f.fact_horas, 'mov_int', f.mov_int, 'fact_int', f.fact_int)
                 from facturacion f where f.semana = extract(week from s.lunes)::int),
      'facturas', (select coalesce(sum(x.valor), 0) from facturas x where x.semana = extract(week from s.lunes)::int and trim(x.numero) <> ''),
      'rep_horas', (select count(*) from tpg_reporte t where t.semana = s.lunes::text and t.tipo = 'horas' and t.serv = 'porteo'))
      order by s.lunes desc), '[]'::jsonb)
    into res from sem s;
  return res;
end $$;

create or replace function rentab_fecha(v text, nombre text) returns date language plpgsql immutable as $$
declare d date;
begin
  if coalesce(v, '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then perform e(nombre || ' no es una fecha válida.'); end if;
  begin d := v::date; exception when others then perform e(nombre || ' no es una fecha válida.'); end;
  if d < date '2026-01-01' or d > date '2100-01-01' then perform e(nombre || ' está fuera de rango.'); end if;
  return d;
end $$;

-- Lo que llama el tablero: tablero + conciliación en una sola respuesta.
create or replace function f_rentab_api(p_desde text, p_hasta text) returns jsonb language plpgsql stable as $$
declare a date := rentab_fecha(p_desde, 'La fecha inicial'); b date := rentab_fecha(p_hasta, 'La fecha final');
begin
  return f_rentab(a, b) || jsonb_build_object('concil', f_rentab_concil(a, b));
end $$;

-- ---------------------------------------------------------------------------------------------
-- 5. Configuración: lectura y guardado
-- ---------------------------------------------------------------------------------------------
create or replace function rentab_num(v jsonb, nombre text, mx numeric default 100000, nulo boolean default false)
returns numeric language plpgsql immutable as $$
declare t text := trim(coalesce(v #>> '{}', '')); x numeric;
begin
  if t = '' then if nulo then return null; else return 0; end if; end if;
  begin x := replace(t, ',', '.')::numeric; exception when others then x := null; end;
  if x is null then perform e(nombre || ' no es un número válido.'); end if;
  if x < 0 or x > mx then perform e(nombre || ' debe estar entre 0 y ' || mx || '.'); end if;
  return round(x, 4);
end $$;

-- p_mes: 'aaaa-mm'. Devuelve parámetros, nómina del mes, costo estándar y el costo de cada unidad del proyecto.
create or replace function f_rentab_config(p_mes text) returns jsonb language plpgsql stable
set search_path to 'public', 'extensions' as $$
declare m date := case when coalesce(p_mes, '') ~ '^[0-9]{4}-[0-9]{2}' then (substr(p_mes, 1, 7) || '-01')::date
                       else date_trunc('month', dia_ec(now()))::date end;
        proys text[] := array(select jsonb_array_elements_text(datos -> 'rentab' -> 'proyectos') from config where id = 1);
begin
  if cardinality(proys) = 0 then proys := array['TPG']; end if;
  return jsonb_build_object(
    'mes', m::text,
    'param', (select datos -> 'rentab' from config where id = 1),
    'tarifa', (select datos -> 'tpg' -> 'tarifaHora' from config where id = 1),
    'movHora', (select datos -> 'tpg' -> 'minMovHora' from config where id = 1),
    'nomina', (select to_jsonb(n) - 'actualizado' - 'por' from costos_nomina n where n.mes <= m order by n.mes desc limit 1),
    'nominaCalc', rentab_nomina(m),
    'estandar', (select to_jsonb(x) - 'id' - 'actualizado' - 'por' from costos_fijos_unidad x where x.placa = '*' and x.mes <= m order by x.mes desc limit 1),
    'unidades', (select coalesce(jsonb_agg(jsonb_build_object('placa', trim(p.placa), 'estado', p.estado, 'nota', p.estado_nota,
                   'propio', (select to_jsonb(x) - 'id' - 'actualizado' - 'por' from costos_fijos_unidad x where upper(trim(x.placa)) = upper(trim(p.placa)) and x.mes <= m order by x.mes desc limit 1),
                   'calc', rentab_fijo(p.placa, m)) order by trim(p.placa)), '[]'::jsonb)
                   from placas p where p.habilitada and upper(p.proyecto) = any (select upper(z) from unnest(proys) z)),
    'placas', (select coalesce(jsonb_agg(trim(placa) order by trim(placa)), '[]'::jsonb) from placas where habilitada),
    'mantHist', (select coalesce(jsonb_agg(jsonb_build_object('placa', placa, 'total', round(tot, 2), 'n', n) order by placa), '[]'::jsonb)
                   from (select trim(g.placa) placa, sum(g.costo_usd) tot, count(*) n
                           from mantenimiento_gastos g where g.fecha > dia_ec(now()) - 90 group by 1) h));
end $$;

-- Nómina estándar de un chofer para un mes.
create or replace function f_rentab_nomina_guardar(o jsonb) returns jsonb language plpgsql as $$
declare m date;
begin
  if coalesce(o ->> 'mes', '') !~ '^[0-9]{4}-[0-9]{2}' then perform e('Elige el mes.'); end if;
  m := (substr(o ->> 'mes', 1, 7) || '-01')::date;
  insert into costos_nomina (mes, sueldo_base, variable_usd, bono_kpi, recargo_nocturno, turnos_mes, nota, por)
  values (m, rentab_num(o -> 'sueldo_base', 'Sueldo base'), rentab_num(o -> 'variable_usd', 'Variable'), rentab_num(o -> 'bono_kpi', 'Bono KPI'),
          rentab_num(o -> 'recargo_nocturno', 'Recargo nocturno'), greatest(rentab_num(o -> 'turnos_mes', 'Turnos al mes', 62), 1),
          left(trim(coalesce(o ->> 'nota', '')), 200), actor())
  on conflict (mes) do update set sueldo_base = excluded.sueldo_base, variable_usd = excluded.variable_usd, bono_kpi = excluded.bono_kpi,
    recargo_nocturno = excluded.recargo_nocturno, turnos_mes = excluded.turnos_mes, nota = excluded.nota, actualizado = now(), por = excluded.por;
  perform audit('rentab_nomina', 'Nómina por chofer · ' || to_char(m, 'YYYY-MM'));
  return rentab_nomina(m);
end $$;

-- Costos propios de una unidad (o de todas, con placa '*') para un mes.
create or replace function f_rentab_costo_guardar(o jsonb) returns jsonb language plpgsql as $$
declare pl text := trim(coalesce(o ->> 'placa', '')); m date;
begin
  if coalesce(o ->> 'mes', '') !~ '^[0-9]{4}-[0-9]{2}' then perform e('Elige el mes.'); end if;
  m := (substr(o ->> 'mes', 1, 7) || '-01')::date;
  if pl <> '*' then
    select trim(placa) into pl from placas where upper(trim(placa)) = upper(pl) limit 1;
    if pl is null then perform e('La placa no está en Recursos › Placas.'); end if;
  end if;
  insert into costos_fijos_unidad (placa, mes, depreciacion_alquiler, seguros, permisos_portuarios, gps, admin_prorrateado, prov_mant_mensual,
                                   dias_operativos, nota, por)
  values (pl, m, rentab_num(o -> 'depreciacion_alquiler', 'Depreciación / alquiler'), rentab_num(o -> 'seguros', 'Seguros'),
          rentab_num(o -> 'permisos_portuarios', 'Permisos portuarios'), rentab_num(o -> 'gps', 'GPS'),
          rentab_num(o -> 'admin_prorrateado', 'Gastos administrativos'), rentab_num(o -> 'prov_mant_mensual', 'Provisión de mantenimiento'),
          rentab_num(o -> 'dias_operativos', 'Días operativos', 31, true), left(trim(coalesce(o ->> 'nota', '')), 200), actor())
  on conflict (upper(trim(placa)), mes) do update set depreciacion_alquiler = excluded.depreciacion_alquiler, seguros = excluded.seguros,
    permisos_portuarios = excluded.permisos_portuarios, gps = excluded.gps, admin_prorrateado = excluded.admin_prorrateado,
    prov_mant_mensual = excluded.prov_mant_mensual, dias_operativos = excluded.dias_operativos, nota = excluded.nota,
    actualizado = now(), por = excluded.por;
  perform audit('rentab_costos', case when pl = '*' then 'Costo estándar de unidad' else pl end || ' · ' || to_char(m, 'YYYY-MM'));
  return rentab_fijo(pl, m);
end $$;

-- Quita el costo propio de una unidad para un mes (vuelve a regir el estándar).
create or replace function f_rentab_costo_quitar(p_placa text, p_mes text) returns jsonb language plpgsql as $$
declare m date;
begin
  if coalesce(p_mes, '') !~ '^[0-9]{4}-[0-9]{2}' then perform e('Elige el mes.'); end if;
  m := (substr(p_mes, 1, 7) || '-01')::date;
  delete from costos_fijos_unidad where upper(trim(placa)) = upper(trim(p_placa)) and mes = m;
  if not found then perform e('Esa unidad no tiene un costo propio en ese mes.'); end if;
  perform audit('rentab_costos_quitar', trim(p_placa) || ' · ' || to_char(m, 'YYYY-MM'));
  return 'true'::jsonb;
end $$;

-- Parámetros del módulo (días operativos, horas productivas, ley laboral, SBU…). La tarifa y los mov/hora no se tocan aquí.
create or replace function f_rentab_param_guardar(o jsonb) returns jsonb language plpgsql as $$
declare k text; v numeric; r jsonb := '{}'::jsonb; s jsonb;
begin
  for k, v in
    select x.k, rentab_num(o -> x.k, x.n, x.mx) from (values
      ('diasOperativos', 'Días operativos', 31::numeric), ('horasProdTurno', 'Horas productivas por turno', 24),
      ('margenAlertaPct', 'Margen de alerta', 100), ('iessPatronalPct', 'Aporte patronal IESS', 30),
      ('decimoTerceroPct', 'Décimo tercero', 20), ('decimoCuarto', 'Décimo cuarto', 1),
      ('fondoReservaPct', 'Fondos de reserva', 20), ('vacacionesPct', 'Vacaciones', 10)) x (k, n, mx)
     where o ? x.k
  loop
    if k in ('diasOperativos', 'horasProdTurno') and v < 1 then perform e('Ese valor debe ser al menos 1.'); end if;
    r := r || jsonb_build_object(k, v);
  end loop;
  if o ? 'sbu' then
    if jsonb_typeof(o -> 'sbu') <> 'object' then perform e('El SBU no es válido.'); end if;
    s := '{}'::jsonb;
    for k in select jsonb_object_keys(o -> 'sbu') loop
      if k !~ '^[0-9]{4}$' then perform e('El año del SBU no es válido.'); end if;
      s := s || jsonb_build_object(k, rentab_num(o -> 'sbu' -> k, 'SBU ' || k, 5000));
    end loop;
    r := r || jsonb_build_object('sbu', s);
  end if;
  update config set datos = jsonb_set(datos, '{rentab}', coalesce(datos -> 'rentab', '{}'::jsonb) || r, true) where id = 1;
  perform audit('rentab_param', left(r::text, 250));
  return (select datos -> 'rentab' from config where id = 1);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 6. Gastos del día
-- ---------------------------------------------------------------------------------------------
-- Filas del día: las placas que tuvieron jornada (para no olvidar ninguna) más lo que ya se guardó.
create or replace function f_rentab_gastos(p_fecha text) returns jsonb language plpgsql stable
set search_path to 'public', 'extensions' as $$
declare f date := rentab_fecha(p_fecha, 'La fecha');
        proys text[] := array(select jsonb_array_elements_text(datos -> 'rentab' -> 'proyectos') from config where id = 1);
begin
  if cardinality(proys) = 0 then proys := array['TPG']; end if;
  return jsonb_build_object('fecha', f::text, 'rows', (
    select coalesce(jsonb_agg(jsonb_build_object('id', id, 'placa', placa, 'turno', turno, 'jornada', jornada,
             'galones', galones, 'combustible_usd', combustible_usd, 'llantas_usd', llantas_usd, 'viaticos_usd', viaticos_usd,
             'otros_usd', otros_usd, 'mant_provision_usd', mant_provision_usd, 'nota', nota) order by placa, turno), '[]'::jsonb)
      from (
        select g.id, coalesce(g.placa, b.placa) placa, coalesce(g.turno, b.turno) turno, (b.placa is not null) jornada,
               g.galones, coalesce(g.combustible_usd, 0) combustible_usd, coalesce(g.llantas_usd, 0) llantas_usd,
               coalesce(g.viaticos_usd, 0) viaticos_usd, coalesce(g.otros_usd, 0) otros_usd, g.mant_provision_usd, coalesce(g.nota, '') nota
          from (select distinct trim(j.placa) placa, rentab_turno(j.turno, j.inicio) turno
                  from jornadas j where j.proyecto = any (proys) and j.placa <> '' and dia_ec(j.inicio - interval '7 hours') = f) b
          full join (select * from gastos_diarios_unidad where fecha = f) g on upper(trim(g.placa)) = upper(b.placa) and g.turno = b.turno) q));
end $$;

-- o: {fecha, rows:[{placa,turno,galones,combustible_usd,llantas_usd,viaticos_usd,otros_usd,mant_provision_usd,nota}]}
-- Una fila sin ningún valor se borra (si existía) o se ignora.
create or replace function f_rentab_gasto_guardar(o jsonb) returns jsonb language plpgsql as $$
declare f date := rentab_fecha(o ->> 'fecha', 'La fecha'); r jsonb; pl text; tu text; nuevo int := 0; borrado int := 0;
        gal numeric; co numeric; ll numeric; vi numeric; ot numeric; mp numeric; hoy date := dia_ec(now());
begin
  if f > hoy then perform e('No se pueden cargar gastos de una fecha futura.'); end if;
  if jsonb_typeof(o -> 'rows') <> 'array' then perform e('No hay filas para guardar.'); end if;
  if jsonb_array_length(o -> 'rows') > 200 then perform e('Demasiadas filas en un solo guardado.'); end if;
  for r in select * from jsonb_array_elements(o -> 'rows') loop
    pl := trim(coalesce(r ->> 'placa', '')); tu := coalesce(r ->> 'turno', '');
    if pl = '' then continue; end if;
    if tu not in ('Diurno', 'Nocturno') then perform e('Elige el turno de la placa ' || pl || '.'); end if;
    select trim(placa) into pl from placas where upper(trim(placa)) = upper(pl) limit 1;
    if pl is null then perform e('La placa ' || trim(r ->> 'placa') || ' no está en Recursos › Placas.'); end if;
    gal := rentab_num(r -> 'galones', 'Galones de ' || pl, 2000, true); co := rentab_num(r -> 'combustible_usd', 'Combustible de ' || pl);
    ll := rentab_num(r -> 'llantas_usd', 'Llantas de ' || pl); vi := rentab_num(r -> 'viaticos_usd', 'Viáticos de ' || pl);
    ot := rentab_num(r -> 'otros_usd', 'Otros de ' || pl); mp := rentab_num(r -> 'mant_provision_usd', 'Provisión de mantenimiento de ' || pl, 100000, true);
    if gal is null and co = 0 and ll = 0 and vi = 0 and ot = 0 and mp is null then
      delete from gastos_diarios_unidad where fecha = f and turno = tu and upper(trim(placa)) = upper(pl);
      if found then borrado := borrado + 1; end if;
      continue;
    end if;
    insert into gastos_diarios_unidad (fecha, turno, placa, galones, combustible_usd, llantas_usd, viaticos_usd, otros_usd, mant_provision_usd, nota, por)
    values (f, tu, pl, gal, co, ll, vi, ot, mp, left(trim(coalesce(r ->> 'nota', '')), 200), actor())
    on conflict (fecha, turno, placa) do update set galones = excluded.galones, combustible_usd = excluded.combustible_usd,
      llantas_usd = excluded.llantas_usd, viaticos_usd = excluded.viaticos_usd, otros_usd = excluded.otros_usd,
      mant_provision_usd = excluded.mant_provision_usd, nota = excluded.nota, actualizado = now(), por = excluded.por;
    nuevo := nuevo + 1;
  end loop;
  perform audit('rentab_gastos', f::text || ' · ' || nuevo || ' fila(s) guardada(s)' || case when borrado > 0 then ', ' || borrado || ' borrada(s)' else '' end);
  return jsonb_build_object('guardadas', nuevo, 'borradas', borrado);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 7. Mantenimiento real (historial con costo)
-- ---------------------------------------------------------------------------------------------
create or replace function f_rentab_mant(p_desde text, p_hasta text) returns jsonb language plpgsql stable as $$
declare a date := rentab_fecha(p_desde, 'La fecha inicial'); b date := rentab_fecha(p_hasta, 'La fecha final');
begin
  return jsonb_build_object(
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'fecha', fecha::text, 'placa', trim(placa),
                 'tipo', tipo_mantenimiento, 'descripcion', descripcion, 'proveedor', proveedor, 'costo', costo_usd) order by fecha desc, creado desc), '[]'::jsonb)
               from mantenimiento_gastos where fecha between a and b),
    'tot', (select jsonb_build_object('preventivo', coalesce(sum(costo_usd) filter (where tipo_mantenimiento = 'preventivo'), 0),
                                      'correctivo', coalesce(sum(costo_usd) filter (where tipo_mantenimiento = 'correctivo'), 0))
              from mantenimiento_gastos where fecha between a and b));
end $$;

-- o: {id (opcional, para editar), fecha, placa, tipo, descripcion, proveedor, costo}
create or replace function f_rentab_mant_guardar(o jsonb) returns jsonb language plpgsql as $$
declare f date := rentab_fecha(o ->> 'fecha', 'La fecha'); pl text := trim(coalesce(o ->> 'placa', '')); tp text := coalesce(o ->> 'tipo', '');
        co numeric := rentab_num(o -> 'costo', 'El costo', 1000000); idd text := nullif(o ->> 'id', '');
begin
  if f > dia_ec(now()) then perform e('La fecha no puede ser futura.'); end if;
  select trim(placa) into pl from placas where upper(trim(placa)) = upper(pl) limit 1;
  if pl is null then perform e('La placa no está en Recursos › Placas.'); end if;
  if tp not in ('preventivo', 'correctivo') then perform e('Elige si fue preventivo o correctivo.'); end if;
  if co <= 0 then perform e('Escribe el costo.'); end if;
  if idd is null then
    insert into mantenimiento_gastos (fecha, placa, tipo_mantenimiento, descripcion, proveedor, costo_usd, por)
    values (f, pl, tp, left(trim(coalesce(o ->> 'descripcion', '')), 200), left(trim(coalesce(o ->> 'proveedor', '')), 80), co, actor());
  else
    update mantenimiento_gastos set fecha = f, placa = pl, tipo_mantenimiento = tp, descripcion = left(trim(coalesce(o ->> 'descripcion', '')), 200),
           proveedor = left(trim(coalesce(o ->> 'proveedor', '')), 80), costo_usd = co where id = idd;
    if not found then perform e('Ese registro ya no existe. Actualiza la pantalla.'); end if;
  end if;
  perform audit('rentab_mant', pl || ' · ' || tp || ' · $' || co || ' · ' || f::text);
  return 'true'::jsonb;
end $$;

create or replace function f_rentab_mant_eliminar(p_id text) returns jsonb language plpgsql as $$
declare g mantenimiento_gastos;
begin
  delete from mantenimiento_gastos where id = p_id returning * into g;
  if g.id is null then perform e('Ese registro ya no existe. Actualiza la pantalla.'); end if;
  perform audit('rentab_mant_borrar', trim(g.placa) || ' · ' || g.tipo_mantenimiento || ' · $' || g.costo_usd || ' · ' || g.fecha::text);
  return 'true'::jsonb;
end $$;

-- Nadie las llama directo: solo api_core (como el resto de las f_*).
revoke all on function rentab_p(text), rentab_sbu(int), rentab_turno(text, timestamptz), rentab_fijo(text, date), rentab_nomina(date),
  f_rentab(date, date), f_rentab_concil(date, date), rentab_fecha(text, text), f_rentab_api(text, text),
  rentab_num(jsonb, text, numeric, boolean), f_rentab_config(text), f_rentab_nomina_guardar(jsonb), f_rentab_costo_guardar(jsonb),
  f_rentab_costo_quitar(text, text), f_rentab_param_guardar(jsonb), f_rentab_gastos(text), f_rentab_gasto_guardar(jsonb),
  f_rentab_mant(text, text), f_rentab_mant_guardar(jsonb), f_rentab_mant_eliminar(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- 8. Enchufar a api_core. Sin permiso en auth(): entra solo el rol admin (despacho, jefatura y demás reciben «no tiene permiso»).
-- ---------------------------------------------------------------------------------------------
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure);
        m0 text := $m$'api_conciliacionViajes','api_logError')$m$;
        m1 text := E'  when ''api_saveItem'' then';
begin
  if d like '%api_rentabilidad%' then return; end if;
  if (length(d) - length(replace(d, m0, ''))) <> length(m0) then raise exception 'marcador de lecturas no único en api_core'; end if;
  if (length(d) - length(replace(d, m1, ''))) <> length(m1) then raise exception 'marcador no único en api_core'; end if;
  -- las lecturas no toman el candado de escritura
  d := replace(d, m0, $m$'api_conciliacionViajes','api_logError','api_rentabilidad','api_rentabConfig','api_rentabGastos','api_rentabMant')$m$);
  d := replace(d, m1,
    E'  -- rentabilidad (solo administrador)\n'
 || E'  when ''api_rentabilidad'' then perform auth(a ->> 0); return f_rentab_api(a ->> 1, a ->> 2);\n'
 || E'  when ''api_rentabConfig'' then perform auth(a ->> 0); return f_rentab_config(a ->> 1);\n'
 || E'  when ''api_rentabNominaGuardar'' then perform auth(a ->> 0); return f_rentab_nomina_guardar(coalesce(a -> 1, ''{}''));\n'
 || E'  when ''api_rentabCostoGuardar'' then perform auth(a ->> 0); return f_rentab_costo_guardar(coalesce(a -> 1, ''{}''));\n'
 || E'  when ''api_rentabCostoQuitar'' then perform auth(a ->> 0); return f_rentab_costo_quitar(a ->> 1, a ->> 2);\n'
 || E'  when ''api_rentabParamGuardar'' then perform auth(a ->> 0); return f_rentab_param_guardar(coalesce(a -> 1, ''{}''));\n'
 || E'  when ''api_rentabGastos'' then perform auth(a ->> 0); return f_rentab_gastos(a ->> 1);\n'
 || E'  when ''api_rentabGastoGuardar'' then perform auth(a ->> 0); return f_rentab_gasto_guardar(coalesce(a -> 1, ''{}''));\n'
 || E'  when ''api_rentabMant'' then perform auth(a ->> 0); return f_rentab_mant(a ->> 1, a ->> 2);\n'
 || E'  when ''api_rentabMantGuardar'' then perform auth(a ->> 0); return f_rentab_mant_guardar(coalesce(a -> 1, ''{}''));\n'
 || E'  when ''api_rentabMantEliminar'' then perform auth(a ->> 0); return f_rentab_mant_eliminar(a ->> 1);\n'
 || m1);
  execute d;
end $$;

-- Revisión: lo cargado hasta ahora
select (select count(*) from costos_nomina) meses_nomina, (select count(*) from costos_fijos_unidad) costos_unidad,
       (select count(*) from gastos_diarios_unidad) gastos_cargados;
