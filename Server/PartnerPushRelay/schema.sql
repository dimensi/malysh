CREATE TABLE IF NOT EXISTS partner_push_relay (
    k Utf8 NOT NULL,
    v Utf8,
    expires Timestamp,
    PRIMARY KEY (k)
) WITH (TTL = Interval("PT0S") ON expires);

CREATE TABLE IF NOT EXISTS partner_push_delivery (
    event_hash Utf8 NOT NULL,
    installation_hash Utf8 NOT NULL,
    row_id Utf8 NOT NULL,
    diary_hash Utf8,
    mutation_hash Utf8,
    activity_hash Utf8,
    environment Utf8,
    route Utf8,
    stage Utf8,
    kind Utf8,
    outcome Utf8,
    reason Utf8,
    transition Utf8,
    push_type Utf8,
    action Utf8,
    delivery_id Utf8,
    sender_version Utf8,
    recipient_version Utf8,
    server_at Int64,
    observed_at Int64,
    latency_ms Int64,
    status Int64,
    expires Timestamp,
    PRIMARY KEY (event_hash, installation_hash, row_id)
) WITH (TTL = Interval("PT0S") ON expires);
