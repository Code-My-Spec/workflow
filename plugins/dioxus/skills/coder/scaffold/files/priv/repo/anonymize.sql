-- Run on a copy of the database before it leaves production (CodeMySpec's
-- backup and restore workflows). Blank out what identifies a person.
UPDATE users SET
  email = 'user' || id || '@example.com',
  name = 'User ' || id,
  password_hash = '';
DELETE FROM tower_sessions.session;
