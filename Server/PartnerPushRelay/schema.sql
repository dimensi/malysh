CREATE TABLE IF NOT EXISTS partner_push_relay (
    k Utf8 NOT NULL,
    v Utf8,
    expires Timestamp,
    PRIMARY KEY (k)
) WITH (TTL = Interval("PT0S") ON expires);
