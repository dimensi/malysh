CREATE TABLE IF NOT EXISTS health_heads (
    family Utf8 NOT NULL,
    version Int64 NOT NULL,
    capability Utf8 NOT NULL,
    PRIMARY KEY (family)
);

CREATE TABLE IF NOT EXISTS health_patches (
    family Utf8 NOT NULL,
    version Int64 NOT NULL,
    reset Bool NOT NULL,
    blob String NOT NULL,
    PRIMARY KEY (family, version)
);
