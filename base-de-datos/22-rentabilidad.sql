-- Módulo «Control de gastos y rentabilidad diaria» (solo administrador).
-- Se puede ejecutar más de una vez. Es aditivo: crea tablas y funciones nuevas, agrega columnas con valor por defecto
-- a `mantenimiento` y suma líneas a `api_core`. No cambia ni borra datos existentes.
--
-- Qué calcula (por día, turno y cupo):
--   · Ingreso facturable  = movimientos pagados × (tarifa por hora ÷ mov por hora) = × $11,50, con tope de 2 mov por placa y hora.
--   · Ingreso potencial   = horas de jornada (tope «horas productivas por turno») × tarifa por hora.
--   · Ingreso perdido     = potencial − facturable; se reparte entre «paradas registradas» y «otras demoras».
--   · Costo total         = costo fijo del turno + combustible + mantenimiento (provisión) + llantas + viáticos + otros.
--   · Margen, punto de equilibrio (mov mínimos para cubrir fijos + diésel) y semáforo.
-- Día operativo = el mismo de la conciliación: día de (t6 − 7 horas), hora de Guayaquil.

-- ---------------------------------------------------------------------------------------------
-- 1. Parámetros (dentro de config.datos -> 'rentab'; lo que ya exista se respeta)
-- ---------------------------------------------------------------------------------------------
update config
   set datos = jsonb_set(datos, '{rentab}',
         jsonb_build_object(
           'proyectos', jsonb_build_array('TPG'),
           'cupos', 5,                 -- cupos autorizados (informativo; la lista real está en la tabla cupos)
           'diasOperativos', 26,       -- lunes a sábado
           'horasProdTurno', 11,       -- horas productivas máximas por turno (11 h × $23 = $253)
           'turnosPorDia', 2,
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
-- Cupos autorizados del proyecto. Un cupo agrupa la placa titular y sus suplentes.
create table if not exists cupos (
  n      int primary key check (n between 1 and 99),
  nombre text not null default '',
  activo boolean not null default true
);
insert into cupos (n, nombre)
select g, 'Cupo ' || g from generate_series(1, coalesce((select (datos -> 'rentab' ->> 'cupos')::int from config where id = 1), 5)) g
 where not exists (select 1 from cupos)
on conflict do nothing;

-- Qué placas ocupan cada cupo y desde/hasta cuándo (titular o suplente).
create table if not exists cupo_placas (
  id    text primary key default nuevo_id(),
  cupo  int  not null references cupos (n) on update cascade on delete cascade,
  placa text not null,
  desde date not null default dia_ec(now()),
  hasta date,
  nota  text not null default '',
  check (hasta is null or hasta >= desde)
);
create index if not exists cupo_placas_placa_ix on cupo_placas (upper(trim(placa)));

-- Costos fijos mensuales por cupo. Rige desde `mes` hasta que se ingrese uno más nuevo.
create table if not exists costos_fijos_unidad (
  id                  text primary key default nuevo_id(),
  cupo                int  not null references cupos (n) on update cascade on delete cascade,
  mes                 date not null check (mes = date_trunc('month', mes)::date),
  n_choferes          numeric not null default 2 check (n_choferes between 0 and 20),
  sueldo_base         numeric not null default 0 check (sueldo_base between 0 and 100000),   -- por chofer, mensual
  variable_usd        numeric not null default 0 check (variable_usd between 0 and 100000),  -- por chofer, mensual
  bono_kpi            numeric not null default 0 check (bono_kpi between 0 and 100000),      -- por chofer, mensual
  recargo_nocturno    numeric not null default 0 check (recargo_nocturno between 0 and 100000), -- total de la unidad
  depreciacion_alquiler numeric not null default 0 check (depreciacion_alquiler between 0 and 100000),
  seguros             numeric not null default 0 check (seguros between 0 and 100000),
  permisos_portuarios numeric not null default 0 check (permisos_portuarios between 0 and 100000),
  gps                 numeric not null default 0 check (gps between 0 and 100000),
  admin_prorrateado   numeric not null default 0 check (admin_prorrateado between 0 and 100000),
  prov_mant_mensual   numeric not null default 0 check (prov_mant_mensual between 0 and 100000), -- provisión de mantenimiento
  dias_operativos     numeric check (dias_operativos is null or dias_operativos between 1 and 31),
  nota                text not null default '',
  actualizado         timestamptz not null default now(),
  por                 text not null default '',
  unique (cupo, mes)
);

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

-- Historial real de mantenimiento con costo (alimenta el promedio que ayuda a fijar la provisión).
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
alter table cupos                 enable row level security;
alter table cupo_placas           enable row level security;
alter table costos_fijos_unidad   enable row level security;
alter table gastos_diarios_unidad enable row level security;
alter table mantenimiento_gastos  enable row level security;
revoke all on cupos, cupo_placas, costos_fijos_unidad, gastos_diarios_unidad, mantenimiento_gastos from anon, authenticated;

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

-- Cupo al que pertenece una placa en un día. 1) asignación directa; 2) cambio de placa ese día; 3) relevo con cambio de unidad.
-- Devuelve null si no se puede ubicar (el tablero lo muestra como «Sin cupo»).
create or replace function cupo_de(p_placa text, p_dia date) returns int language sql stable as $$
  select coalesce(
    (select cp.cupo from cupo_placas cp
      where upper(trim(cp.placa)) = upper(trim(p_placa)) and p_dia >= cp.desde and p_dia <= coalesce(cp.hasta, 'infinity'::date)
      order by cp.desde desc limit 1),
    (select cp.cupo from cambios_placa c
       join cupo_placas cp on upper(trim(cp.placa)) = upper(trim(c.placa_ant)) and p_dia >= cp.desde and p_dia <= coalesce(cp.hasta, 'infinity'::date)
      where upper(trim(c.placa_nueva)) = upper(trim(p_placa)) and dia_ec(c.creado - interval '7 hours') = p_dia
      order by c.creado desc, cp.desde desc limit 1),
    (select cp.cupo from relevos r
       join cupo_placas cp on upper(trim(cp.placa)) = upper(trim(r.placa)) and p_dia >= cp.desde and p_dia <= coalesce(cp.hasta, 'infinity'::date)
      where coalesce(trim(r.placa_nueva), '') <> '' and upper(trim(r.placa_nueva)) = upper(trim(p_placa))
        and dia_ec(r.creado - interval '7 hours') = p_dia
      order by r.creado desc limit 1)) $$;

-- Costo fijo mensual de un cupo en un mes (usa el último mes cargado igual o anterior).
create or replace function rentab_fijo(p_cupo int, p_mes date) returns jsonb language plpgsql stable as $$
declare f costos_fijos_unidad; nom numeric; apo numeric; ben numeric; tot numeric; dias numeric; sbu numeric;
        iess numeric := coalesce(rentab_p('iessPatronalPct'), 11.15);
        d13  numeric := coalesce(rentab_p('decimoTerceroPct'), 8.33);
        d14  numeric := coalesce(rentab_p('decimoCuarto'), 1);
        fr   numeric := coalesce(rentab_p('fondoReservaPct'), 8.33);
        vac  numeric := coalesce(rentab_p('vacacionesPct'), 4.17);
begin
  select * into f from costos_fijos_unidad where cupo = p_cupo and mes <= p_mes order by mes desc limit 1;
  if f.id is null then return null; end if;
  sbu := rentab_sbu(extract(year from p_mes)::int);
  nom := f.n_choferes * (f.sueldo_base + f.variable_usd + f.bono_kpi);       -- nómina del mes
  apo := nom + f.recargo_nocturno;                                            -- base de los beneficios de ley
  ben := apo * (iess + d13 + fr + vac) / 100 + d14 * f.n_choferes * sbu / 12;
  tot := apo + ben + f.depreciacion_alquiler + f.seguros + f.permisos_portuarios + f.gps + f.admin_prorrateado;
  dias := coalesce(f.dias_operativos, rentab_p('diasOperativos'), 26);
  return jsonb_build_object('desde', f.mes::text, 'nomina', round(nom, 2), 'recargo', f.recargo_nocturno, 'beneficios', round(ben, 2),
    'depreciacion', f.depreciacion_alquiler, 'seguros', f.seguros, 'permisos', f.permisos_portuarios, 'gps', f.gps, 'admin', f.admin_prorrateado,
    'total', round(tot, 2), 'dias', dias, 'fijo_dia', round(tot / dias, 4),
    'prov_mant_mes', f.prov_mant_mensual, 'prov_mant_dia', round(f.prov_mant_mensual / dias, 4), 'sbu', sbu);
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4. Tablero: una fila por día × turno × cupo
-- ---------------------------------------------------------------------------------------------
create or replace function f_rentab(p_desde date, p_hasta date) returns jsonb language plpgsql stable
set search_path to 'public', 'extensions' as $$
declare
  tarifa numeric := coalesce((select (datos -> 'tpg' ->> 'tarifaHora')::numeric from config where id = 1), 23);
  mh numeric := coalesce((select (datos -> 'tpg' ->> 'minMovHora')::numeric from config where id = 1), 2);
  pm numeric;
  hprod numeric := coalesce(rentab_p('horasProdTurno'), 11);
  tpd numeric := greatest(coalesce(rentab_p('turnosPorDia'), 2), 1);
  malerta numeric := coalesce(rentab_p('margenAlertaPct'), 10);
  proys text[] := array(select jsonb_array_elements_text(datos -> 'rentab' -> 'proyectos') from config where id = 1);
  ini timestamptz;
  res jsonb;
begin
  if p_desde is null or p_hasta is null or p_hasta < p_desde then perform e('Elige un rango de fechas válido.'); end if;
  if p_hasta - p_desde > 124 then perform e('Elige un rango de máximo 4 meses.'); end if;
  if mh <= 0 then mh := 2; end if;
  if cardinality(proys) = 0 then proys := array['TPG']; end if;
  pm := case when tarifa > 0 then tarifa / mh else 11.5 end;
  ini := (p_desde::text || ' 00:00:00-05')::timestamptz - interval '2 days';

  with
  cp as (select n, nombre from cupos where activo),
  dias as (select g::date dia from generate_series(p_desde::timestamp, p_hasta::timestamp, interval '1 day') g),
  mv0 as (
    select v.placa, rentab_turno(v.turno, v.t6) turno, dia_ec(v.t6 - interval '7 hours') dia,
           date_trunc('hour', v.t6 at time zone 'America/Guayaquil') hr, v.t6
      from viajes v
     where v.creado >= ini and v.proyecto = any (proys) and v.estado = 'finalizado' and v.t6 is not null
       and dia_ec(v.t6 - interval '7 hours') between p_desde and p_hasta),
  mv as (select m.*, row_number() over (partition by m.placa, m.hr order by m.t6) rn from mv0 m),
  mvc as (select m.*, coalesce(cupo_de(m.placa, m.dia), 0) cupo, (m.rn <= mh) pag from mv m),
  mov_a as (
    select dia, turno, cupo, count(*) mov, count(*) filter (where pag) mov_pag, count(*) filter (where not pag) mov_exc,
           count(distinct (placa, hr)) h_mov, array_agg(distinct trim(placa) order by trim(placa)) placas
      from mvc group by 1, 2, 3),
  jo as (
    select dia_ec(j.inicio - interval '7 hours') dia, rentab_turno(j.turno, j.inicio) turno,
           coalesce(cupo_de(j.placa, dia_ec(j.inicio - interval '7 hours')), 0) cupo,
           least(greatest(extract(epoch from coalesce(j.fin, now()) - j.inicio) / 3600, 0), hprod) h
      from jornadas j
     where j.inicio >= ini and j.proyecto = any (proys) and j.placa <> ''
       and dia_ec(j.inicio - interval '7 hours') between p_desde and p_hasta),
  jor_a as (select dia, turno, cupo, sum(h) horas, count(*) jornadas from jo group by 1, 2, 3),
  pa as (
    select dia_ec(p.inicio - interval '7 hours') dia, rentab_turno(p.turno, p.inicio) turno, p.motivo,
           coalesce(cupo_de(p.placa, dia_ec(p.inicio - interval '7 hours')), 0) cupo,
           least(greatest(extract(epoch from coalesce(p.fin, now()) - p.inicio) / 3600, 0), hprod) h
      from paradas p
     where p.inicio >= ini and p.proyecto = any (proys)
       and dia_ec(p.inicio - interval '7 hours') between p_desde and p_hasta),
  par_a as (select dia, turno, cupo, sum(h) h_par from pa group by 1, 2, 3),
  par_m as (select motivo, sum(h) h, count(*) n from pa group by 1),
  ga as (
    select g.fecha dia, g.turno, coalesce(cupo_de(g.placa, g.fecha), 0) cupo, g.galones, g.combustible_usd, g.llantas_usd,
           g.viaticos_usd, g.otros_usd, g.mant_provision_usd
      from gastos_diarios_unidad g where g.fecha between p_desde and p_hasta),
  gas_a as (
    select dia, turno, cupo, sum(galones) gal, sum(combustible_usd) comb, sum(llantas_usd) llan, sum(viaticos_usd) viat,
           sum(otros_usd) otros, sum(mant_provision_usd) mant_man, count(*) n_g
      from ga group by 1, 2, 3),
  meses as (select distinct date_trunc('month', dia)::date mes from dias),
  fx as (select c.n cupo, m.mes, rentab_fijo(c.n, m.mes) f from cp c cross join meses m),
  act as (
    select dia, turno, cupo from mov_a union select dia, turno, cupo from jor_a
    union select dia, turno, cupo from par_a union select dia, turno, cupo from gas_a),
  grid as (
    select d.dia, t.turno, c.n cupo from dias d cross join (values ('Diurno'), ('Nocturno')) t (turno) cross join cp c
     where extract(dow from d.dia) <> 0
    union select dia, turno, cupo from act),
  r0 as (
    select g.dia, g.turno, g.cupo,
           coalesce(m.mov, 0) mov, coalesce(m.mov_pag, 0) mov_pag, coalesce(m.mov_exc, 0) mov_exc, coalesce(m.h_mov, 0) h_mov,
           coalesce(m.placas, '{}'::text[]) placas,
           coalesce(j.horas, 0) horas, coalesce(j.jornadas, 0) jornadas, coalesce(p.h_par, 0) h_par,
           coalesce(a.gal, 0) gal, coalesce(a.comb, 0) comb, coalesce(a.llan, 0) llan, coalesce(a.viat, 0) viat,
           coalesce(a.otros, 0) otros, a.mant_man, coalesce(a.n_g, 0) n_g, x.f
      from grid g
      left join mov_a m on m.dia = g.dia and m.turno = g.turno and m.cupo = g.cupo
      left join jor_a j on j.dia = g.dia and j.turno = g.turno and j.cupo = g.cupo
      left join par_a p on p.dia = g.dia and p.turno = g.turno and p.cupo = g.cupo
      left join gas_a a on a.dia = g.dia and a.turno = g.turno and a.cupo = g.cupo
      left join fx x on x.cupo = g.cupo and x.mes = date_trunc('month', g.dia)::date),
  r1 as (
    select r0.*, mov_pag * pm fact, horas * tarifa pot,
           greatest(horas * tarifa - mov_pag * pm, 0) perd,
           coalesce((f ->> 'fijo_dia')::numeric, 0) / tpd fijo_t,
           coalesce(mant_man, coalesce((f ->> 'prov_mant_dia')::numeric, 0) / tpd) mant
      from r0),
  r2 as (
    select r1.*, least(h_par * tarifa, perd) perd_par, perd - least(h_par * tarifa, perd) perd_otros,
           fijo_t + comb + mant + llan + viat + otros costo,
           case when horas > 0 then mov / horas end prod
      from r1),
  r3 as (
    select r2.*, fact - costo margen, case when fact > 0 then (fact - costo) / fact * 100 end margen_pct,
           ceil((fijo_t + comb) / pm) pe_mov, ceil(costo / pm) pe_tot
      from r2),
  r4 as (
    select r3.*, case
             when n_g = 0 then 'gris'
             when mov_pag < pe_mov then 'rojo'
             when margen_pct is null or margen_pct < malerta or (prod is not null and prod < mh) then 'amarillo'
             else 'verde' end sem
      from r3)
  select jsonb_build_object(
    'param', jsonb_build_object('tarifa', tarifa, 'movHora', mh, 'pm', pm, 'horasProdTurno', hprod, 'turnosPorDia', tpd,
                                'margenAlertaPct', malerta, 'diasOperativos', rentab_p('diasOperativos')),
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'dia', dia::text, 'turno', turno, 'cupo', cupo, 'placas', to_jsonb(placas),
        'mov', mov, 'mov_pag', mov_pag, 'mov_exc', mov_exc, 'h_mov', h_mov, 'horas', round(horas, 2), 'jornadas', jornadas,
        'prod', round(prod, 3), 'fact', round(fact, 2), 'pot', round(pot, 2), 'perd', round(perd, 2),
        'perd_par', round(perd_par, 2), 'perd_otros', round(perd_otros, 2), 'h_par', round(h_par, 2),
        'fijo', round(fijo_t, 2), 'comb', round(comb, 2), 'gal', round(gal, 2), 'llan', round(llan, 2), 'viat', round(viat, 2),
        'otros', round(otros, 2), 'mant', round(mant, 2), 'costo', round(costo, 2), 'margen', round(margen, 2),
        'margen_pct', round(margen_pct, 1), 'pe_mov', pe_mov, 'pe_tot', pe_tot, 'sem', sem, 'gastos', n_g > 0)
        order by dia desc, cupo, turno desc) from r4), '[]'::jsonb),
    'cupos', (select coalesce(jsonb_agg(jsonb_build_object('n', n, 'nombre', nombre) order by n), '[]'::jsonb) from cp),
    'motivos', (select coalesce(jsonb_agg(jsonb_build_object('motivo', motivo, 'horas', round(h, 1), 'n', n, 'usd', round(h * tarifa, 2)) order by h desc), '[]'::jsonb) from par_m),
    'sinCupo', (select coalesce(jsonb_agg(jsonb_build_object('placa', placa, 'mov', n) order by n desc), '[]'::jsonb)
                  from (select trim(placa) placa, count(*) n from mvc where cupo = 0 group by 1) s),
    'sinCostos', (select coalesce(jsonb_agg(c.n order by c.n), '[]'::jsonb) from cp c where rentab_fijo(c.n, date_trunc('month', p_hasta)::date) is null),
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
    select v.placa, dia_ec(v.t6 - interval '7 hours') dia, date_trunc('hour', v.t6 at time zone 'America/Guayaquil') hr, v.t6
      from viajes v
     where v.creado >= (d1::text || ' 00:00:00-05')::timestamptz - interval '2 days' and v.proyecto = any (proys)
       and v.estado = 'finalizado' and v.t6 is not null and dia_ec(v.t6 - interval '7 hours') between d1 and d2),
  mv as (select m.*, row_number() over (partition by m.placa, m.hr order by m.t6) rn from mv0 m),
  sem as (
    select date_trunc('week', dia)::date lunes, count(*) mov, count(*) filter (where rn <= mh) pag,
           count(*) filter (where rn > mh) exc, count(distinct (placa, hr)) h_mov
      from mv group by 1)
  select coalesce(jsonb_agg(jsonb_build_object(
      'semana', extract(week from s.lunes)::int, 'lunes', s.lunes::text, 'mov', s.mov, 'pag', s.pag, 'exc', s.exc, 'h_mov', s.h_mov,
      'fact', round(s.pag * pm, 2),
      'hoja', (select jsonb_build_object('unidades', f.unidades, 'dias', f.dias, 'horas_con_mov', f.horas_con_mov, 'mov_real', f.mov_real,
                                         'mov_exc', f.mov_exc, 'fact_horas', f.fact_horas, 'mov_int', f.mov_int, 'fact_int', f.fact_int)
                 from facturacion f where f.semana = extract(week from s.lunes)::int),
      'facturas', (select coalesce(sum(x.valor), 0) from facturas x where x.semana = extract(week from s.lunes)::int and trim(x.numero) <> ''),
      'rep_horas', (select count(*) from tpg_reporte t where t.semana = s.lunes::text and t.tipo = 'horas' and t.serv = 'porteo'))
      order by s.lunes desc), '[]'::jsonb)
    into res from sem s;
  return res;
end $$;

-- Lo que llama el tablero: texto → fechas, y tablero + conciliación en una sola respuesta.
create or replace function rentab_fecha(v text, nombre text) returns date language plpgsql immutable as $$
declare d date;
begin
  if coalesce(v, '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then perform e(nombre || ' no es una fecha válida.'); end if;
  begin d := v::date; exception when others then perform e(nombre || ' no es una fecha válida.'); end;
  if d < date '2026-01-01' or d > date '2100-01-01' then perform e(nombre || ' está fuera de rango.'); end if;
  return d;
end $$;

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
    'cupos', (select coalesce(jsonb_agg(jsonb_build_object('n', n, 'nombre', nombre, 'activo', activo) order by n), '[]'::jsonb) from cupos),
    'placasCupo', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'cupo', cupo, 'placa', trim(placa), 'desde', desde::text,
                     'hasta', hasta::text, 'nota', nota) order by cupo, placa, desde), '[]'::jsonb) from cupo_placas),
    'costos', (select coalesce(jsonb_agg(jsonb_build_object('cupo', c.n, 'nombre', c.nombre,
                  'row', (select to_jsonb(x) - 'id' - 'actualizado' - 'por' from costos_fijos_unidad x where x.cupo = c.n and x.mes <= m order by x.mes desc limit 1),
                  'calc', rentab_fijo(c.n, m)) order by c.n), '[]'::jsonb) from cupos c where c.activo),
    'placas', (select coalesce(jsonb_agg(trim(placa) order by trim(placa)), '[]'::jsonb) from placas where habilitada),
    'top', (select coalesce(jsonb_agg(jsonb_build_object('placa', placa, 'mov', n, 'dias', d) order by n desc), '[]'::jsonb)
              from (select trim(v.placa) placa, count(*) n, count(distinct dia_ec(v.t6 - interval '7 hours')) d
                      from viajes v where v.proyecto = any (proys) and v.estado = 'finalizado' and v.t6 > now() - interval '14 days'
                     group by 1 order by 2 desc limit 20) t),
    'mantHist', (select coalesce(jsonb_agg(jsonb_build_object('cupo', cupo, 'total', round(tot, 2), 'n', n) order by cupo), '[]'::jsonb)
                   from (select coalesce(cupo_de(g.placa, g.fecha), 0) cupo, sum(g.costo_usd) tot, count(*) n
                           from mantenimiento_gastos g where g.fecha > dia_ec(now()) - 90 group by 1) h));
end $$;

-- Cupos y qué placas los ocupan. o: {cupos:[{n,nombre,activo}], placas:[{cupo,placa,desde,hasta,nota}]}
-- Un cupo que ya no se lista queda inactivo (no se borra: conserva su historial de costos).
create or replace function f_rentab_cupos_guardar(o jsonb) returns jsonb language plpgsql as $$
declare c jsonb; p jsonb; cn int; pl text; d1 date; d2 date; k int := 0; hoy date := dia_ec(now()); arr jsonb := '[]'::jsonb; dup text;
begin
  if jsonb_typeof(o -> 'cupos') <> 'array' or jsonb_array_length(o -> 'cupos') = 0 then perform e('Agrega al menos un cupo.'); end if;
  if jsonb_array_length(o -> 'cupos') > 30 then perform e('Máximo 30 cupos.'); end if;
  if jsonb_typeof(coalesce(o -> 'placas', '[]'::jsonb)) <> 'array' then perform e('La lista de placas no es válida.'); end if;
  update cupos set activo = false;
  for c in select * from jsonb_array_elements(o -> 'cupos') loop
    cn := rentab_num(c -> 'n', 'El número de cupo', 99)::int;
    if cn < 1 then perform e('El número de cupo debe ser desde 1.'); end if;
    insert into cupos (n, nombre, activo) values (cn, left(trim(coalesce(c ->> 'nombre', '')), 40), coalesce((c ->> 'activo')::boolean, true))
    on conflict (n) do update set nombre = excluded.nombre, activo = excluded.activo;
  end loop;
  for p in select * from jsonb_array_elements(coalesce(o -> 'placas', '[]'::jsonb)) loop
    pl := upper(trim(coalesce(p ->> 'placa', '')));
    if pl = '' then continue; end if;
    cn := rentab_num(p -> 'cupo', 'El cupo de la placa ' || pl, 99)::int;
    if not exists (select 1 from cupos q where q.n = cn) then perform e('El cupo ' || cn || ' no existe.'); end if;
    if not exists (select 1 from placas q where upper(trim(q.placa)) = pl) then perform e('La placa ' || pl || ' no está en Recursos › Placas.'); end if;
    d1 := coalesce(nullif(p ->> 'desde', ''), hoy::text)::date; d2 := nullif(p ->> 'hasta', '')::date;
    if d2 is not null and d2 < d1 then perform e('La placa ' || pl || ': «hasta» no puede ser anterior a «desde».'); end if;
    arr := arr || jsonb_build_array(jsonb_build_object('ix', jsonb_array_length(arr), 'cupo', cn, 'placa', pl,
             'desde', d1::text, 'hasta', d2::text, 'nota', left(trim(coalesce(p ->> 'nota', '')), 100)));
  end loop;
  select a.placa into dup
    from jsonb_to_recordset(arr) a (ix int, cupo int, placa text, desde date, hasta date, nota text)
    join jsonb_to_recordset(arr) b (ix int, cupo int, placa text, desde date, hasta date, nota text) on a.placa = b.placa and a.ix < b.ix
   where a.desde <= coalesce(b.hasta, 'infinity'::date) and b.desde <= coalesce(a.hasta, 'infinity'::date) limit 1;
  if dup is not null then perform e('La placa ' || dup || ' está en dos cupos al mismo tiempo. Corrige las fechas.'); end if;
  delete from cupo_placas;
  insert into cupo_placas (cupo, placa, desde, hasta, nota)
  select r.cupo, r.placa, r.desde, r.hasta, r.nota from jsonb_to_recordset(arr) r (ix int, cupo int, placa text, desde date, hasta date, nota text);
  get diagnostics k = row_count;
  perform audit('rentab_cupos', jsonb_array_length(o -> 'cupos') || ' cupo(s), ' || k || ' placa(s) asignada(s)');
  return to_jsonb(k);
end $$;

-- Costos fijos de un cupo para un mes.
create or replace function f_rentab_costo_guardar(o jsonb) returns jsonb language plpgsql as $$
declare cu int := rentab_num(o -> 'cupo', 'El cupo', 99)::int; m date;
begin
  if coalesce(o ->> 'mes', '') !~ '^[0-9]{4}-[0-9]{2}' then perform e('Elige el mes.'); end if;
  m := (substr(o ->> 'mes', 1, 7) || '-01')::date;
  if not exists (select 1 from cupos where n = cu) then perform e('Ese cupo no existe.'); end if;
  insert into costos_fijos_unidad (cupo, mes, n_choferes, sueldo_base, variable_usd, bono_kpi, recargo_nocturno, depreciacion_alquiler,
                                   seguros, permisos_portuarios, gps, admin_prorrateado, prov_mant_mensual, dias_operativos, nota, por)
  values (cu, m, rentab_num(o -> 'n_choferes', 'Número de choferes', 20), rentab_num(o -> 'sueldo_base', 'Sueldo base'),
          rentab_num(o -> 'variable_usd', 'Variable'), rentab_num(o -> 'bono_kpi', 'Bono KPI'),
          rentab_num(o -> 'recargo_nocturno', 'Recargo nocturno'), rentab_num(o -> 'depreciacion_alquiler', 'Depreciación / alquiler'),
          rentab_num(o -> 'seguros', 'Seguros'), rentab_num(o -> 'permisos_portuarios', 'Permisos portuarios'),
          rentab_num(o -> 'gps', 'GPS'), rentab_num(o -> 'admin_prorrateado', 'Gastos administrativos'),
          rentab_num(o -> 'prov_mant_mensual', 'Provisión de mantenimiento'),
          rentab_num(o -> 'dias_operativos', 'Días operativos', 31, true), left(trim(coalesce(o ->> 'nota', '')), 200), actor())
  on conflict (cupo, mes) do update set n_choferes = excluded.n_choferes, sueldo_base = excluded.sueldo_base,
    variable_usd = excluded.variable_usd, bono_kpi = excluded.bono_kpi, recargo_nocturno = excluded.recargo_nocturno,
    depreciacion_alquiler = excluded.depreciacion_alquiler, seguros = excluded.seguros, permisos_portuarios = excluded.permisos_portuarios,
    gps = excluded.gps, admin_prorrateado = excluded.admin_prorrateado, prov_mant_mensual = excluded.prov_mant_mensual,
    dias_operativos = excluded.dias_operativos, nota = excluded.nota, actualizado = now(), por = excluded.por;
  perform audit('rentab_costos', 'Costos fijos del cupo ' || cu || ' · ' || to_char(m, 'YYYY-MM'));
  return rentab_fijo(cu, m);
end $$;

-- Parámetros del módulo (días operativos, horas productivas, ley laboral, SBU…). La tarifa y los mov/hora no se tocan aquí.
create or replace function f_rentab_param_guardar(o jsonb) returns jsonb language plpgsql as $$
declare k text; v numeric; r jsonb := '{}'::jsonb; s jsonb;
begin
  for k, v in
    select x.k, rentab_num(o -> x.k, x.n, x.mx) from (values
      ('diasOperativos', 'Días operativos', 31::numeric), ('horasProdTurno', 'Horas productivas por turno', 24), ('turnosPorDia', 'Turnos por día', 3),
      ('margenAlertaPct', 'Margen de alerta', 100), ('iessPatronalPct', 'Aporte patronal IESS', 30), ('decimoTerceroPct', 'Décimo tercero', 20),
      ('decimoCuarto', 'Décimo cuarto', 1), ('fondoReservaPct', 'Fondos de reserva', 20), ('vacacionesPct', 'Vacaciones', 10)) x (k, n, mx)
     where o ? x.k
  loop
    if k in ('diasOperativos', 'horasProdTurno') and v < 1 then perform e('Ese valor debe ser al menos 1.'); end if;
    if k = 'turnosPorDia' and (v < 1 or v <> floor(v)) then perform e('Los turnos por día deben ser un entero desde 1.'); end if;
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
    select coalesce(jsonb_agg(jsonb_build_object('id', id, 'placa', placa, 'turno', turno, 'jornada', jornada, 'cupo', coalesce(cupo_de(placa, f), 0),
             'galones', galones, 'combustible_usd', combustible_usd, 'llantas_usd', llantas_usd, 'viaticos_usd', viaticos_usd,
             'otros_usd', otros_usd, 'mant_provision_usd', mant_provision_usd, 'nota', nota) order by coalesce(cupo_de(placa, f), 99), placa, turno), '[]'::jsonb)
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
    'rows', (select coalesce(jsonb_agg(jsonb_build_object('id', id, 'fecha', fecha::text, 'placa', trim(placa), 'cupo', coalesce(cupo_de(placa, fecha), 0),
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
revoke all on function rentab_p(text), rentab_sbu(int), rentab_turno(text, timestamptz), cupo_de(text, date), rentab_fijo(int, date),
  f_rentab(date, date), f_rentab_concil(date, date), rentab_fecha(text, text), f_rentab_api(text, text),
  rentab_num(jsonb, text, numeric, boolean), f_rentab_config(text), f_rentab_cupos_guardar(jsonb), f_rentab_costo_guardar(jsonb),
  f_rentab_param_guardar(jsonb), f_rentab_gastos(text), f_rentab_gasto_guardar(jsonb), f_rentab_mant(text, text),
  f_rentab_mant_guardar(jsonb), f_rentab_mant_eliminar(text) from public, anon, authenticated;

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
 || E'  when ''api_rentabCuposGuardar'' then perform auth(a ->> 0); return f_rentab_cupos_guardar(coalesce(a -> 1, ''{}''));\n'
 || E'  when ''api_rentabCostoGuardar'' then perform auth(a ->> 0); return f_rentab_costo_guardar(coalesce(a -> 1, ''{}''));\n'
 || E'  when ''api_rentabParamGuardar'' then perform auth(a ->> 0); return f_rentab_param_guardar(coalesce(a -> 1, ''{}''));\n'
 || E'  when ''api_rentabGastos'' then perform auth(a ->> 0); return f_rentab_gastos(a ->> 1);\n'
 || E'  when ''api_rentabGastoGuardar'' then perform auth(a ->> 0); return f_rentab_gasto_guardar(coalesce(a -> 1, ''{}''));\n'
 || E'  when ''api_rentabMant'' then perform auth(a ->> 0); return f_rentab_mant(a ->> 1, a ->> 2);\n'
 || E'  when ''api_rentabMantGuardar'' then perform auth(a ->> 0); return f_rentab_mant_guardar(coalesce(a -> 1, ''{}''));\n'
 || E'  when ''api_rentabMantEliminar'' then perform auth(a ->> 0); return f_rentab_mant_eliminar(a ->> 1);\n'
 || m1);
  execute d;
end $$;

-- Revisión: cupos y costos cargados
select c.n, c.nombre, c.activo, (select count(*) from cupo_placas p where p.cupo = c.n) placas,
       (select count(*) from costos_fijos_unidad f where f.cupo = c.n) meses_con_costos
  from cupos c order by c.n;
