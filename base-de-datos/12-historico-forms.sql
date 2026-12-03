-- Histórico del Google Forms «PORTEO TPG (Respuestas)»: viajes del 22/09/2026 al 15/11/2026 (antes de usar la app).
-- Solo consulta. Tabla aparte: NO toca viajes, estadísticas, facturación, conciliación, resumen ni el puente.
-- Aditivo: 1 tabla nueva + 1 función nueva + 1 caso nuevo en api_core (solo administrador).
-- Los datos se cargan después con 12-historico-datos-1.sql, -2 y -3.

create table if not exists historico_forms (
  id            text primary key,
  registrado    timestamptz not null,           -- «Marca temporal» del Forms
  fecha         timestamptz not null,           -- fecha del viaje para los filtros = «Marca temporal» (las horas escritas a mano a veces traen a.m./p.m. cambiado)
  chofer        text not null default '',       -- nombre como está en Choferes (si se encontró)
  chofer_form   text not null default '',       -- nombre como lo escribió en el Forms
  chofer_id     text not null default '',
  placa         text not null default '',
  turno         text not null default '',
  medida        text not null default '',
  contenedor    text not null default '',
  origen        text not null default '',
  destino       text not null default '',
  t1 timestamptz, t2 timestamptz, t3 timestamptz, t4 timestamptz, t5 timestamptz, t6 timestamptz,
  observacion   text not null default '',
  repetido      boolean not null default false  -- mismo contenedor enviado otra vez en menos de 1 hora
);
create index if not exists historico_forms_fecha on historico_forms (fecha);
alter table historico_forms enable row level security;
revoke all on table historico_forms from anon, authenticated;

-- Consulta con filtros: {desde:'2026-11-01', hasta:'2026-11-15', placa:'GBP5899', chofer:'SALAZAR'}
create or replace function f_historico_forms(o jsonb) returns jsonb language plpgsql stable as $$
declare
  d1 date := nullif(o ->> 'desde', '')::date;
  d2 date := nullif(o ->> 'hasta', '')::date;
  pl text := upper(trim(coalesce(o ->> 'placa', '')));
  ch text := upper(trim(coalesce(o ->> 'chofer', '')));
  r jsonb;
begin
  with f as (
    select h.*, (h.fecha at time zone 'America/Guayaquil')::date as dia
    from historico_forms h
    where (d1 is null or (h.fecha at time zone 'America/Guayaquil')::date >= d1)
      and (d2 is null or (h.fecha at time zone 'America/Guayaquil')::date <= d2)
      and (pl = '' or h.placa = pl)
      and (ch = '' or upper(h.chofer) like '%' || ch || '%' or upper(h.chofer_form) like '%' || ch || '%')
  )
  select jsonb_build_object(
    'rango', (select jsonb_build_object('min', min(dia), 'max', max(dia)) from (select (fecha at time zone 'America/Guayaquil')::date dia from historico_forms) x),
    'placas', (select coalesce(jsonb_agg(distinct placa order by placa), '[]') from historico_forms),
    'tot', (select jsonb_build_object('viajes', count(*), 'unidades', count(distinct placa), 'choferes', count(distinct chofer),
                                      'dias', count(distinct dia), 'repetidos', count(*) filter (where repetido),
                                      'diurno', count(*) filter (where turno = 'Diurno'), 'nocturno', count(*) filter (where turno = 'Nocturno')) from f),
    'porPlaca', (select coalesce(jsonb_agg(x order by x.viajes desc), '[]') from
                  (select placa, count(*) viajes, count(distinct dia) dias, jsonb_agg(distinct dia order by dia) lista from f group by placa) x),
    'porChofer', (select coalesce(jsonb_agg(x order by x.viajes desc), '[]') from
                  (select chofer, count(*) viajes, count(distinct dia) dias, count(distinct placa) unidades from f group by chofer) x),
    'porDia', (select coalesce(jsonb_agg(x order by x.dia), '[]') from
                  (select dia, count(*) viajes, count(distinct placa) unidades from f group by dia) x),
    'filas', (select coalesce(jsonb_agg(jsonb_build_object('fecha', ms(fecha), 'placa', placa, 'chofer', chofer, 'turno', turno, 'medida', medida,
                                      'contenedor', contenedor, 'origen', origen, 'destino', destino, 't2', ms(t2), 't6', ms(t6),
                                      'obs', observacion, 'rep', repetido) order by fecha desc), '[]')
              from (select * from f order by fecha desc limit 3000) y)
  ) into r;
  return r;
end $$;
revoke all on function f_historico_forms(jsonb) from public, anon, authenticated;

-- api_core: se agrega el caso sin reescribir el resto de la función (solo administrador; es de consulta, no hace fila)
do $$
declare d text := pg_get_functiondef('public.api_core(text,jsonb)'::regprocedure); m1 text := E'  when ''api_resumen'' then'; m2 text := '''api_resumen'',''api_conciliacion''';
begin
  if d like '%api_historicoForms%' then return; end if;
  if (length(d) - length(replace(d, m1, ''))) <> length(m1) then raise exception 'marcador 1 no único'; end if;
  if (length(d) - length(replace(d, m2, ''))) <> length(m2) then raise exception 'marcador 2 no único'; end if;
  d := replace(d, m2, '''api_resumen'',''api_historicoForms'',''api_conciliacion''');
  d := replace(d, m1, E'  when ''api_historicoForms'' then perform auth(a ->> 0); return f_historico_forms(coalesce(a -> 1, ''{}''));\n' || m1);
  execute d;
end $$;
