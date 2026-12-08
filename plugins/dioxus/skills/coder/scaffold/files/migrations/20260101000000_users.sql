create table users (
    id bigint generated always as identity primary key,
    email text not null unique,
    name text not null,
    -- Null until the member chooses a password: a mailed link signs them in.
    password_hash text,
    -- When the member first used a mailed link, which shows the email is theirs.
    confirmed_at timestamptz,
    created_at timestamptz not null default now()
);

-- A mailed sign-in link, kept as the hash of its token. Used once.
create table login_links (
    token_hash text primary key,
    user_id bigint not null references users(id) on delete cascade,
    created_at timestamptz not null default now()
);
