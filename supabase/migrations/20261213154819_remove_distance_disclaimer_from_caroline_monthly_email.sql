create or replace function private.caroline_km_mail_payload(p_month date)
returns jsonb
language sql stable set search_path = ''
as $$
  with entries as (
    select coalesce(m.km, 0::numeric) as km, coalesce(m.missing, 0) as missing,
           coalesce(m.trips, '[]'::jsonb) as trips
    from (values (p_month)) month(month_start)
    left join private.caroline_km_months m using (month_start)
  ), weeks as (
    select t.week_start, string_agg(format('<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>',
      to_char(t.date, 'DD/MM/YYYY'), private.html_escape(t.departure),
      private.html_escape(t.arrival),
      coalesce(replace(to_char(t.km, 'FM999999990.00'), '.', ','), 'Distance manquante')),
      '' order by t.date, t.step) as rows
    from entries e cross join lateral jsonb_to_recordset(e.trips)
      as t(date date, step bigint, week_start date, departure text, arrival text, km numeric)
    group by t.week_start
  )
  select jsonb_build_object(
    'from', jsonb_build_object('email','info@avs-admin.re','name','AVS'),
    'recipients', jsonb_build_array(jsonb_build_object('email','avs.run974@gmail.com','name','AVS')),
    'content', jsonb_build_object(
      'subject', 'Forfait km Caroline - ' || to_char(p_month, 'MM/YYYY'),
      'text_body', 'Le tableau des trajets et des estimations figure dans la version HTML.',
      'html_body', format(
        '<h2>Forfait km Caroline Tuduri - %s</h2><p>Total des distances connues : <strong>%s km</strong></p>'
        || '<p>Estimation si le total annuel est de 5 000 km ou moins : <strong>%s &euro;</strong><br>'
        || 'Estimation si le total annuel d&eacute;passe 5 000 km : <strong>%s &euro;</strong></p>%s'
        || '<p>AVS : 4 chemin des Pamplemousses, 97450 Saint-Louis.</p>%s',
        to_char(p_month, 'MM/YYYY'),
        replace(to_char(e.km, 'FM999999990.00'), '.', ','),
        replace(to_char(a.low_estimate, 'FM999999990.00'), '.', ','),
        replace(to_char(a.high_estimate, 'FM999999990.00'), '.', ','),
        case when e.missing > 0 then format(
          '<p>Bilan provisoire : %s trajet(s) sans distance, non inclus dans les montants.</p>',
          e.missing) else '' end,
        coalesce((select string_agg(format(
          '<h3>Semaine du %s au %s</h3><table border="1" cellpadding="5"><thead><tr>'
          || '<th>Date</th><th>D&eacute;part</th><th>Arriv&eacute;e</th><th>Distance (km)</th>'
          || '</tr></thead><tbody>%s</tbody></table>',
          to_char(week_start, 'DD/MM/YYYY'), to_char(week_start + 6, 'DD/MM/YYYY'), rows),
          '' order by week_start) from weeks), '<p>Aucun trajet sur ce mois.</p>')
      )
    )
  )
  from entries e cross join lateral private.caroline_km_amounts(e.km) a;
$$;
