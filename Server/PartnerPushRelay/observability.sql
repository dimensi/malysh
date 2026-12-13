DECLARE $environment AS Utf8;

$now = CurrentUtcTimestamp();
$now_ms = CAST(DateTime::ToMilliseconds($now) AS Int64);
$hour = $now_ms - 60 * 60 * 1000;
$mature = $now_ms - 15 * 60 * 1000;
$cohort_start = $mature - 60 * 60 * 1000;

-- One scan for measured rows; an accepted end can have both a receipt and a
-- separate lifecycle observation, so give those checks separate join keys.
$rows = SELECT event_hash, installation_hash, row_id, diary_hash, activity_hash,
    delivery_id, environment, transition, push_type, server_at, stage, status,
    stage = "apns" AND status = 200 AND outcome = "accepted" AND route != "cleanup"
        AND recipient_version != "" AND server_at <= $mature AS mature_accepted,
    action
FROM partner_push_delivery
WHERE environment = $environment AND expires > $now
    AND server_at BETWEEN $cohort_start AND $now_ms
    AND (stage = "apns" OR (stage = "skip" AND reason = "end_without_activity_token")
        OR (stage = "client_ack" AND action = "fallback_delivered"));

$facts = SELECT event_hash, installation_hash, row_id, diary_hash, activity_hash,
    delivery_id, environment, transition, push_type, server_at, stage, status, action,
    ListFilter([
        IF(server_at >= $hour, "count", ""),
        IF(mature_accepted AND delivery_id != "", "receipt", ""),
        IF(mature_accepted AND action = "end" AND activity_hash != "" AND server_at >= $hour,
            "completion", "")
    ], ($mode) -> { RETURN $mode != "" }) AS modes
FROM $rows;

$keys = SELECT f.*,
    IF(modes = "receipt", delivery_id, ""u) AS match_delivery,
    CASE
        WHEN modes = "completion" THEN activity_hash
        WHEN modes = "receipt" AND push_type = "liveactivity" AND action IN ("update", "end")
            THEN activity_hash
        ELSE ""u
    END AS match_activity,
    IF(modes = "completion", "ended"u, transition) AS match_transition,
    IF(modes = "completion", "lifecycle"u, push_type) AS match_type
FROM $facts AS f FLATTEN LIST BY modes;

-- One scan for acknowledgements. Lifecycle and fallback never count as receipt.
$acks = SELECT environment, event_hash, installation_hash, diary_hash, server_at,
    transition AS match_transition, delivery_id AS match_delivery,
    CASE
        WHEN action = "activity_content" AND transition = "created" THEN ""u
        ELSE activity_hash
    END AS match_activity,
    CASE
        WHEN action IN ("nse", "app_background", "app_foreground") THEN "alert"u
        WHEN action = "activity_content" THEN "liveactivity"u
        ELSE "lifecycle"u
    END AS match_type
FROM partner_push_delivery
WHERE environment = $environment AND expires > $now AND stage = "client_ack"
    AND server_at <= $now_ms
    AND action IN ("nse", "app_background", "app_foreground", "activity_content",
        "activity_ended", "activity_dismissed");

-- Collapse multiple matching client actions to the first server observation
-- per APNs attempt (and keep unmatched attempts in the denominator).
$matched = SELECT f.event_hash AS event_hash, f.installation_hash AS installation_hash,
    f.diary_hash AS diary_hash, f.activity_hash AS activity_hash, f.modes AS mode,
    f.stage AS stage, f.status AS status, f.action AS action, f.server_at AS server_at,
    MIN(a.server_at) AS ack_at
FROM $keys AS f LEFT JOIN $acks AS a
    ON f.environment = a.environment AND f.event_hash = a.event_hash
    AND f.installation_hash = a.installation_hash AND f.diary_hash = a.diary_hash
    AND f.match_delivery = a.match_delivery AND f.match_type = a.match_type
    AND f.match_transition = a.match_transition AND f.match_activity = a.match_activity
GROUP BY f.event_hash, f.installation_hash, f.row_id, f.diary_hash, f.activity_hash,
    f.modes, f.stage, f.status, f.action, f.server_at;

-- COUNT(DISTINCT ...) splits the YDB plan into separate scan/join branches.
$totals = SELECT
    COUNT_IF(mode = "count" AND stage = "apns" AND status = 410) AS apns_410,
    COUNT_IF(mode = "count" AND stage = "apns" AND status = 429) AS apns_429,
    COUNT_IF(mode = "count" AND stage = "apns" AND status BETWEEN 500 AND 599) AS apns_5xx,
    COUNT_IF(mode = "receipt") AS eligible,
    COUNT_IF(mode = "receipt" AND ack_at IS NULL) AS missing,
    PERCENTILE(IF(mode = "receipt" AND ack_at IS NOT NULL,
        IF(ack_at < server_at, 0, ack_at - server_at), NULL), 0.95) AS p95,
    ListLength(AGGREGATE_LIST_DISTINCT(IF(mode = "count" AND stage = "skip",
        AsTuple(event_hash, installation_hash), NULL))) AS end_without_token,
    ListLength(AGGREGATE_LIST_DISTINCT(IF(mode = "completion" AND ack_at IS NULL,
        AsTuple(installation_hash, diary_hash, activity_hash), NULL))) AS suspect_cards,
    COUNT_IF(mode = "count" AND stage = "client_ack" AND action = "fallback_delivered") AS fallback_delivered
FROM $matched;

SELECT apns_410, apns_429, apns_5xx, eligible,
    IF(eligible > 0, 100.0 * CAST(missing AS Double) / CAST(eligible AS Double), 0.0) AS missing_pct,
    COALESCE(p95, 0.0) AS ack_p95_ms,
    end_without_token, suspect_cards, fallback_delivered
FROM $totals;
