create table matrix (
    id serial primary key,

    -- the type-name axis (all three should resolve identically)
    ts_plain        timestamp,
    tstz_alias      timestamptz,
    tstz_verbose    timestamp with time zone,

    -- the not null axis
    tstz_alias_nn   timestamptz not null,
    tstz_verbose_nn timestamp with time zone not null,

    -- the default axis (note: default does not imply not null)
    tstz_default    timestamptz default current_timestamp,
    tstz_default_nn timestamptz default current_timestamp not null,

    -- uuid axis
    uuid_nullable   uuid,
    uuid_nn         uuid not null
);
