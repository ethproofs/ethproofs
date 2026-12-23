SET lock_timeout = '5s';

DROP TRIGGER IF EXISTS trigger_update_proofs_daily_stats ON proofs;

DROP TRIGGER IF EXISTS trigger_update_prover_daily_stats ON proofs;

DROP FUNCTION IF EXISTS update_proofs_daily_stats();

DROP FUNCTION IF EXISTS update_prover_daily_stats();

CREATE OR REPLACE FUNCTION public.refresh_daily_proof_stats()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  window_start date := CURRENT_DATE - 1;
  window_end date := CURRENT_DATE + 1;
BEGIN
  INSERT INTO public.proofs_daily_stats (
    date,
    avg_cost,
    median_cost,
    avg_latency,
    median_latency,
    total_proofs
  )
  SELECT
    DATE(p.proved_timestamp),
    COALESCE(AVG(c.num_gpus::double precision * gpi.hourly_price * (p.proving_time::numeric / 3600000.0)::double precision), 0),
    COALESCE(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY c.num_gpus::double precision * gpi.hourly_price * (p.proving_time::numeric / 3600000.0)::double precision), 0),
    COALESCE(AVG(p.proving_time)::integer, 0),
    COALESCE(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY p.proving_time)::integer, 0),
    COUNT(p.proof_id)
  FROM public.proofs p
  JOIN public.cluster_versions cv ON p.cluster_version_id = cv.id
  JOIN public.clusters c ON cv.cluster_id = c.id
  LEFT JOIN public.gpu_price_index gpi ON p.gpu_price_index_id = gpi.id
  WHERE p.proof_status = 'proved'
    AND p.proved_timestamp >= window_start
    AND p.proved_timestamp < window_end
  GROUP BY DATE(p.proved_timestamp)
  ON CONFLICT (date) DO UPDATE SET
    avg_cost = EXCLUDED.avg_cost,
    median_cost = EXCLUDED.median_cost,
    avg_latency = EXCLUDED.avg_latency,
    median_latency = EXCLUDED.median_latency,
    total_proofs = EXCLUDED.total_proofs;

  INSERT INTO public.prover_daily_stats (
    date,
    team_id,
    avg_cost,
    median_cost,
    avg_latency,
    median_latency,
    total_proofs
  )
  SELECT
    DATE(p.proved_timestamp),
    p.team_id,
    COALESCE(AVG(c.num_gpus::double precision * gpi.hourly_price * (p.proving_time::numeric / 3600000.0)::double precision), 0),
    COALESCE(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY c.num_gpus::double precision * gpi.hourly_price * (p.proving_time::numeric / 3600000.0)::double precision), 0),
    COALESCE(AVG(p.proving_time)::integer, 0),
    COALESCE(PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY p.proving_time)::integer, 0),
    COUNT(p.proof_id)
  FROM public.proofs p
  JOIN public.cluster_versions cv ON p.cluster_version_id = cv.id
  JOIN public.clusters c ON cv.cluster_id = c.id
  LEFT JOIN public.gpu_price_index gpi ON p.gpu_price_index_id = gpi.id
  WHERE p.proof_status = 'proved'
    AND p.proved_timestamp >= window_start
    AND p.proved_timestamp < window_end
  GROUP BY DATE(p.proved_timestamp), p.team_id
  ON CONFLICT (date, team_id) DO UPDATE SET
    avg_cost = EXCLUDED.avg_cost,
    median_cost = EXCLUDED.median_cost,
    avg_latency = EXCLUDED.avg_latency,
    median_latency = EXCLUDED.median_latency,
    total_proofs = EXCLUDED.total_proofs;
EXCEPTION
  WHEN OTHERS THEN
    RAISE LOG 'Error in refresh_daily_proof_stats: %', SQLERRM;
    RAISE;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.refresh_daily_proof_stats() FROM PUBLIC, anon, authenticated;

SELECT cron.unschedule(jobid)
FROM cron.job
WHERE jobname = 'refresh-daily-proof-stats';

SELECT cron.schedule(
  'refresh-daily-proof-stats',
  '4-59/5 * * * *',
  'SELECT public.refresh_daily_proof_stats();'
);

SELECT public.refresh_daily_proof_stats();
