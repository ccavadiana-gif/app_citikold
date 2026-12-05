-- =====================================================================
-- 19 · ROLLBACK del Paso 2: vuelve a chk(), acceso() y api() como estaban tras el Paso 1
-- ---------------------------------------------------------------------
-- Borra también las tablas dispositivos y rescate (se pierden los dispositivos «conocidos» y el código de rescate).
-- AVISO: la app nueva envía «PIN~dispositivo» también a los choferes; con las funciones antiguas eso rompe el
-- ingreso de choferes. Si haces este rollback, revierte también el PR del Paso 2 en GitHub (botón «Revert»).
-- Una sola transacción; se puede ejecutar más de una vez.
-- =====================================================================
begin;

CREATE OR REPLACE FUNCTION public.chk(p_id text, p_pin text)
 RETURNS choferes
 LANGUAGE plpgsql
 SET search_path TO 'public', 'extensions'
AS $function$
declare c choferes;
begin
  select * into c from choferes where id = p_id;
  if c.id is null or not c.habilitada then perform e('Chofer no encontrado.'); end if;
  perform bloqueo('c' || c.id);
  if trim(c.pin) = '' then perform e('Tu PIN aún no está generado. Pídelo a despacho.'); end if;
  if solo_digitos(c.pin) = '' or solo_digitos(c.pin) <> solo_digitos(p_pin) then
    perform e_pin('Cédula o PIN incorrecto', 'c' || c.id);
  end if;
  delete from intentos where k = 'c' || c.id;
  return c;
end $function$

;

CREATE OR REPLACE FUNCTION public.acceso(p_pin text)
 RETURNS accesos
 LANGUAGE plpgsql
 SET search_path TO 'public', 'extensions'
AS $function$
declare q text := coalesce(p_pin, ''); i int; cod text; cid text; a accesos;
begin
  i := length(q) - strpos(reverse(q), '~') + 1;
  if strpos(q, '~') > 0 then cod := left(q, i - 1); cid := substr(q, i + 1); else cod := q; cid := ''; end if;
  cid := coalesce(nullif(left(regexp_replace(cid, '[^A-Za-z0-9]', '', 'g'), 24), ''), 'x');
  if not exists (select 1 from accesos where activo) then
    perform e('Falta configurar el PIN de despacho (tabla accesos).');
  end if;
  perform bloqueo('adm_' || cid);
  if exists (select 1 from intentos where k = 'admG' and hasta > now() and n >= 30) then
    perform e('Demasiados intentos fallidos. Espera ' || cfg_num('minBloqueo') || ' minutos e inténtalo de nuevo.');
  end if;
  select * into a from accesos where activo and pin = cod
   order by case rol when 'admin' then 5 when 'despacho' then 4 when 'mantenimiento' then 3 when 'gerencia' then 2 else 1 end desc
   limit 1;
  if a.id is null then perform e_pin('PIN incorrecto', 'adm_' || cid); end if;
  delete from intentos where k = 'adm_' || cid;
  return a;
end $function$

;

CREATE OR REPLACE FUNCTION public.api(fn text, args jsonb DEFAULT '[]'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare r jsonb; msg text; det text; ctx text; st text; lid bigint;
begin
  begin
    r := api_core(fn, coalesce(args, '[]'::jsonb));
    return jsonb_build_object('ok', r);
  exception when others then
    st := sqlstate;
    get stacked diagnostics msg = message_text, det = pg_exception_detail, ctx = pg_exception_context;
    if det like 'fallo:%' then    -- PIN equivocado: se cuenta el intento aunque lo demás se deshaga
      perform fallo(substr(det, 7));
      if substr(det, 7) like 'adm\_%' then perform fallo('admG'); end if;
    end if;
    if st = 'P0001' then
      return jsonb_build_object('error', msg);
    end if;
    if (select count(*) from log_errores where fecha > now() - interval '10 minutes') < 200 then
      insert into log_errores (quien, funcion, mensaje)
      values ('servidor', left(fn, 60), left(st || ' ' || msg || ' | ' || coalesce(ctx, ''), 600))
      returning id into lid;
    end if;
    return jsonb_build_object('error', 'Ocurrió un error interno. Avisa a Citikold' ||
                              case when lid is not null then ' (ref ' || lid || ')' else '' end || '.');
  end;
end $function$

;

grant execute on function public.api(text, jsonb) to anon, authenticated;

drop function if exists public.f_rescate(jsonb);
drop function if exists public.rescate_nuevo();
drop function if exists public.alerta_acceso(text);
drop function if exists public.pin_parte(text);
drop table if exists public.dispositivos;
drop table if exists public.rescate;

delete from public.intentos where k in ('resc') or k like 'c%~%';

commit;
notify pgrst, 'reload schema';

select 'Rollback del Paso 2 aplicado' as resultado;
