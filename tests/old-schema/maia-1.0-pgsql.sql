-- Maia 1.0's own schema for pgsql (maia-pgsql.sql of about 2010 to 2014, schema
-- version 15), without its comments and its lists of languages and of
-- SpamAssassin's rules: for tests/old-database.sh. License: GPL, as Maia's.
CREATE TABLE users (
  id                SERIAL PRIMARY KEY,
  priority          INTEGER DEFAULT '7' NOT NULL,
  policy_id         INTEGER DEFAULT '1' NOT NULL,
  email             BYTEA NOT NULL UNIQUE,
  maia_user_id      INTEGER NOT NULL,
  maia_domain_id    INTEGER NOT NULL
);
CREATE UNIQUE INDEX users_idx_email ON users(email);
CREATE INDEX users_idx_maia_user_id ON users(maia_user_id);
CREATE TABLE mailaddr (
  id                   SERIAL PRIMARY KEY,
  priority             INTEGER DEFAULT '7' NOT NULL,
  email                BYTEA NOT NULL UNIQUE
);
CREATE UNIQUE INDEX mailaddr_idx_email ON mailaddr(email);
CREATE TABLE wblist (
  rid                  INTEGER NOT NULL,
  sid                  INTEGER NOT NULL,
  wb                   CHAR(1) NOT NULL,
  PRIMARY KEY (rid,sid)
);
CREATE TABLE policy (
  id                   SERIAL PRIMARY KEY,
  policy_name          VARCHAR(255),
  virus_lover          CHAR(1) DEFAULT 'Y',
  spam_lover           CHAR(1) DEFAULT 'Y',
  banned_files_lover   CHAR(1) DEFAULT 'Y',
  bad_header_lover     CHAR(1) DEFAULT 'Y',
  bypass_virus_checks  CHAR(1) DEFAULT 'Y',
  bypass_spam_checks   CHAR(1) DEFAULT 'Y',
  bypass_banned_checks CHAR(1) DEFAULT 'Y',
  bypass_header_checks CHAR(1) DEFAULT 'Y',
  discard_viruses      CHAR(1) DEFAULT 'N',
  discard_spam         CHAR(1) DEFAULT 'N',
  discard_banned_files CHAR(1) DEFAULT 'N',
  discard_bad_headers  CHAR(1) DEFAULT 'N',
  spam_modifies_subj   CHAR(1) DEFAULT 'N',
  spam_quarantine_to   VARCHAR(64) DEFAULT NULL,
  spam_tag_level       NUMERIC(7,3) DEFAULT '999',
  spam_tag2_level      NUMERIC(7,3) DEFAULT '999',
  spam_kill_level      NUMERIC(7,3) DEFAULT '999'
);
CREATE TABLE maia_config (
   id					INTEGER DEFAULT '0' PRIMARY KEY,
   enable_user_autocreation		CHAR(1) DEFAULT 'N' NOT NULL,
   enable_false_negative_management	CHAR(1) DEFAULT 'Y' NOT NULL,
   enable_stats_tracking		CHAR(1) DEFAULT 'Y' NOT NULL,
   enable_virus_scanning		CHAR(1) DEFAULT 'Y' NOT NULL,
   enable_spam_filtering		CHAR(1) DEFAULT 'Y' NOT NULL,
   enable_banned_files_checking		CHAR(1) DEFAULT 'Y' NOT NULL,
   enable_bad_header_checking		CHAR(1) DEFAULT 'Y' NOT NULL,
   enable_charts			CHAR(1) DEFAULT 'N' NOT NULL,
   enable_spamtraps			CHAR(1) DEFAULT 'N' NOT NULL,
   enable_stats_reporting		CHAR(1) DEFAULT 'N' NOT NULL,
   enable_address_linking		CHAR(1) DEFAULT 'Y' NOT NULL,
   enable_privacy_invasion              CHAR(1) DEFAULT 'N' NOT NULL,
   enable_username_changes              CHAR(1) DEFAULT 'Y' NOT NULL,
   internal_auth			CHAR(1) DEFAULT 'N' NOT NULL,
   system_default_user_is_local         CHAR(1) DEFAULT 'Y' NOT NULL,
   user_virus_scanning                  CHAR(1) DEFAULT 'Y' NOT NULL,
   user_spam_filtering                  CHAR(1) DEFAULT 'Y' NOT NULL,
   user_banned_files_checking           CHAR(1) DEFAULT 'Y' NOT NULL,
   user_bad_header_checking             CHAR(1) DEFAULT 'Y' NOT NULL,
   admin_email				VARCHAR(255),
   expiry_period			INTEGER DEFAULT '30',
   ham_cache_expiry_period		INTEGER DEFAULT '5',
   reminder_threshold_count		INTEGER DEFAULT '100',
   reminder_threshold_size		INTEGER DEFAULT '500000',
   reminder_template_file		VARCHAR(255) DEFAULT 'reminder.tpl',
   reminder_login_url			VARCHAR(255),
   newuser_template_file		VARCHAR(255) DEFAULT 'newuser.tpl',
   smtp_server				VARCHAR(255) DEFAULT 'localhost',
   smtp_port				INTEGER DEFAULT '10025',
   currency_label			VARCHAR(15) DEFAULT '$',
   bandwidth_cost			NUMERIC(14,2) DEFAULT '0.0' NOT NULL,
   chart_ham_colour			VARCHAR(32) DEFAULT '#DDDDB7',
   chart_spam_colour			VARCHAR(32) DEFAULT '#FFAAAA',
   chart_virus_colour			VARCHAR(32) DEFAULT '#CCFFCC',
   chart_fp_colour			VARCHAR(32) DEFAULT '#C4CA73',
   chart_fn_colour			VARCHAR(32) DEFAULT '#FF7575',
   chart_suspected_ham_colour		VARCHAR(32) DEFAULT '#FFFFB7',
   chart_suspected_spam_colour		VARCHAR(32) DEFAULT '#FFCCCC',
   chart_wl_colour			VARCHAR(32) DEFAULT '#eeeeee',
   chart_bl_colour			VARCHAR(32) DEFAULT '#888888',
   chart_background_colour		VARCHAR(32) DEFAULT '#B0ECFF',
   chart_font_colour			VARCHAR(32) DEFAULT '#3D3D50',
   chart_autogeneration_interval	INTEGER DEFAULT '60',
   banner_title				VARCHAR(255) DEFAULT 'Maia Mailguard',
   use_icons				CHAR(1) DEFAULT 'Y' NOT NULL,
   use_logo				CHAR(1) DEFAULT 'Y' NOT NULL,
   logo_url				VARCHAR(255) DEFAULT 'http://www.maiamailguard.com/',
   logo_file				VARCHAR(255) DEFAULT 'images/maia-logotoolbar.gif',
   logo_alt_text			VARCHAR(255) DEFAULT 'Maia Mailguard Home Page',
   virus_info_url			VARCHAR(255) DEFAULT 'http://www.google.com/search?q=%%VIRUSNAME%%+virus+information',
   virus_lookup				VARCHAR(20) DEFAULT 'google',
   primary_report_server		VARCHAR(255) DEFAULT 'maia.renaissoft.com',
   primary_report_port			INTEGER DEFAULT '443',
   secondary_report_server		VARCHAR(255),
   secondary_report_port		INTEGER DEFAULT '443',
   reporter_sitename			VARCHAR(255),
   reporter_username			VARCHAR(50),
   reporter_password			VARCHAR(50),
   size_limit				INTEGER DEFAULT '1000000',
   oversize_policy			CHAR(1) DEFAULT 'B' NOT NULL,
   sa_score_set				INTEGER DEFAULT '0' NOT NULL,
   key_file				VARCHAR(255) DEFAULT 'blowfish.key'
);
CREATE TABLE maia_languages (
   id			SERIAL PRIMARY KEY,
   language_name	VARCHAR(100) NOT NULL,
   abbreviation		CHAR(2) NOT NULL UNIQUE,
   installed		CHAR(1) DEFAULT 'N' NOT NULL
);
CREATE UNIQUE INDEX maia_languages_idx_abbreviation ON maia_languages(abbreviation);
CREATE TABLE maia_users (
   id				SERIAL PRIMARY KEY,
   user_name			VARCHAR(255) NOT NULL UNIQUE,
   user_level			CHAR(1) DEFAULT 'U' NOT NULL,
   reminders            	CHAR(1) DEFAULT 'Y' NOT NULL,
   charts               	CHAR(1) DEFAULT 'N' NOT NULL,
   primary_email_id		INTEGER DEFAULT '0' NOT NULL,
   language			VARCHAR(10) DEFAULT 'en' NOT NULL,
   charset			VARCHAR(20) DEFAULT 'ISO-8859-1' NOT NULL,
   spamtrap			CHAR(1) DEFAULT 'N' NOT NULL,
   password			VARCHAR(32),
   auto_whitelist		CHAR(1) DEFAULT 'Y' NOT NULL,
   items_per_page		INTEGER DEFAULT '50' NOT NULL,
   spam_quarantine_sort		CHAR(2) DEFAULT 'XA' NOT NULL,
   virus_quarantine_sort	CHAR(2) DEFAULT 'DA' NOT NULL,
   header_quarantine_sort	CHAR(2) DEFAULT 'DA' NOT NULL,
   attachment_quarantine_sort	CHAR(2) DEFAULT 'DA' NOT NULL,
   ham_cache_sort		CHAR(2) DEFAULT 'XD' NOT NULL,
   discard_ham			CHAR(1) DEFAULT 'N' NOT NULL,
   theme_id			INTEGER DEFAULT '1' NOT NULL,
   quarantine_digest_interval  INTEGER  DEFAULT '0' NOT NULL,
   last_digest_sent   TIMESTAMP,
   truncate_subject  INTEGER  DEFAULT '20' NOT NULL,
   truncate_email  INTEGER  DEFAULT '20' NOT NULL
);
CREATE UNIQUE INDEX maia_users_idx_user_name ON maia_users(user_name);
CREATE UNIQUE INDEX primary_email_idx ON maia_users(primary_email_id);
CREATE TABLE maia_domains (
   id				SERIAL PRIMARY KEY,
   domain			VARCHAR(255) NOT NULL UNIQUE,
   reminders			CHAR(1) DEFAULT 'N' NOT NULL,
   charts			CHAR(1) DEFAULT 'N' NOT NULL,
   enable_user_autocreation	CHAR(1) DEFAULT 'Y' NOT NULL,
   language			VARCHAR(10) DEFAULT 'en' NOT NULL,
   charset			VARCHAR(20) DEFAULT 'ISO-8859-1' NOT NULL,
   routing_domain               VARCHAR(255) DEFAULT '' NOT NULL,
   transport                    VARCHAR(255) DEFAULT ':' NOT NULL
);
CREATE UNIQUE INDEX maia_domains_idx_domain ON maia_domains(domain);
CREATE INDEX maia_domains_idx_routing_domain ON maia_domains(routing_domain);
CREATE TABLE maia_domain_admins (
   domain_id		INTEGER NOT NULL,
   admin_id		INTEGER NOT NULL,
   PRIMARY KEY (domain_id, admin_id)
);
CREATE TABLE maia_stats (
   user_id		INTEGER DEFAULT '0' NOT NULL,
   oldest_suspected_ham_date	TIMESTAMP,
   newest_suspected_ham_date	TIMESTAMP,
   smallest_suspected_ham_size	INTEGER DEFAULT '0' NOT NULL,
   largest_suspected_ham_size	INTEGER DEFAULT '0' NOT NULL,
   total_suspected_ham_size	BIGINT DEFAULT '0' NOT NULL,
   lowest_suspected_ham_score	NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   highest_suspected_ham_score	NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   total_suspected_ham_score	NUMERIC(14,3) DEFAULT '0.0' NOT NULL,
   total_suspected_ham_items	INTEGER DEFAULT '0' NOT NULL,
   oldest_ham_date	TIMESTAMP,
   newest_ham_date	TIMESTAMP,
   smallest_ham_size	INTEGER DEFAULT '0' NOT NULL,
   largest_ham_size	INTEGER DEFAULT '0' NOT NULL,
   total_ham_size	BIGINT DEFAULT '0' NOT NULL,
   lowest_ham_score	NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   highest_ham_score	NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   total_ham_score	NUMERIC(14,3) DEFAULT '0.0' NOT NULL,
   total_ham_items	INTEGER DEFAULT '0' NOT NULL,
   oldest_wl_date	TIMESTAMP,
   newest_wl_date	TIMESTAMP,
   smallest_wl_size	INTEGER DEFAULT '0' NOT NULL,
   largest_wl_size	INTEGER DEFAULT '0' NOT NULL,
   total_wl_size	BIGINT DEFAULT '0' NOT NULL,
   total_wl_items	INTEGER DEFAULT '0' NOT NULL,
   oldest_bl_date	TIMESTAMP,
   newest_bl_date	TIMESTAMP,
   smallest_bl_size	INTEGER DEFAULT '0' NOT NULL,
   largest_bl_size	INTEGER DEFAULT '0' NOT NULL,
   total_bl_size	BIGINT DEFAULT '0' NOT NULL,
   total_bl_items	INTEGER DEFAULT '0' NOT NULL,
   oldest_suspected_spam_date	TIMESTAMP,
   newest_suspected_spam_date	TIMESTAMP,
   smallest_suspected_spam_size	INTEGER DEFAULT '0' NOT NULL,
   largest_suspected_spam_size	INTEGER DEFAULT '0' NOT NULL,
   total_suspected_spam_size	BIGINT DEFAULT '0' NOT NULL,
   lowest_suspected_spam_score	NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   highest_suspected_spam_score	NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   total_suspected_spam_score	NUMERIC(14,3) DEFAULT '0.0' NOT NULL,
   total_suspected_spam_items	INTEGER DEFAULT '0' NOT NULL,
   oldest_fp_date	TIMESTAMP,
   newest_fp_date	TIMESTAMP,
   smallest_fp_size	INTEGER DEFAULT '0' NOT NULL,
   largest_fp_size	INTEGER DEFAULT '0' NOT NULL,
   total_fp_size	BIGINT DEFAULT '0' NOT NULL,
   lowest_fp_score	NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   highest_fp_score	NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   total_fp_score	NUMERIC(14,3) DEFAULT '0.0' NOT NULL,
   total_fp_items	INTEGER DEFAULT '0' NOT NULL,
   oldest_fn_date	TIMESTAMP,
   newest_fn_date	TIMESTAMP,
   smallest_fn_size	INTEGER DEFAULT '0' NOT NULL,
   largest_fn_size	INTEGER DEFAULT '0' NOT NULL,
   total_fn_size	BIGINT DEFAULT '0' NOT NULL,
   lowest_fn_score	NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   highest_fn_score	NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   total_fn_score	NUMERIC(14,3) DEFAULT '0.0' NOT NULL,
   total_fn_items	INTEGER DEFAULT '0' NOT NULL,
   oldest_spam_date	TIMESTAMP,
   newest_spam_date	TIMESTAMP,
   smallest_spam_size	INTEGER DEFAULT '0' NOT NULL,
   largest_spam_size	INTEGER DEFAULT '0' NOT NULL,
   total_spam_size	BIGINT DEFAULT '0' NOT NULL,
   lowest_spam_score	NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   highest_spam_score	NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   total_spam_score	NUMERIC(14,3) DEFAULT '0.0' NOT NULL,
   total_spam_items	INTEGER DEFAULT '0' NOT NULL,
   oldest_virus_date	TIMESTAMP,
   newest_virus_date	TIMESTAMP,
   smallest_virus_size	INTEGER DEFAULT '0' NOT NULL,
   largest_virus_size	INTEGER DEFAULT '0' NOT NULL,
   total_virus_size	BIGINT DEFAULT '0' NOT NULL,
   total_virus_items	INTEGER DEFAULT '0' NOT NULL,
   oldest_bad_header_date	TIMESTAMP,
   newest_bad_header_date	TIMESTAMP,
   smallest_bad_header_size	INTEGER DEFAULT '0' NOT NULL,
   largest_bad_header_size	INTEGER DEFAULT '0' NOT NULL,
   total_bad_header_size	BIGINT DEFAULT '0' NOT NULL,
   total_bad_header_items	INTEGER DEFAULT '0' NOT NULL,
   oldest_banned_file_date	TIMESTAMP,
   newest_banned_file_date	TIMESTAMP,
   smallest_banned_file_size	INTEGER DEFAULT '0' NOT NULL,
   largest_banned_file_size	INTEGER DEFAULT '0' NOT NULL,
   total_banned_file_size	BIGINT DEFAULT '0' NOT NULL,
   total_banned_file_items	INTEGER DEFAULT '0' NOT NULL,
   oldest_oversized_date	TIMESTAMP,
   newest_oversized_date	TIMESTAMP,
   smallest_oversized_size	INTEGER DEFAULT '0' NOT NULL,
   largest_oversized_size	INTEGER DEFAULT '0' NOT NULL,
   total_oversized_size		BIGINT DEFAULT '0' NOT NULL,
   total_oversized_items	INTEGER DEFAULT '0' NOT NULL,
   PRIMARY KEY (user_id)
);
CREATE TABLE maia_mail (
   id               SERIAL PRIMARY KEY,
   received_date    TIMESTAMP NOT NULL,
   size             INTEGER NOT NULL,
   sender_email     BYTEA NOT NULL,
   envelope_to      BYTEA NOT NULL,
   subject          VARCHAR(255) NOT NULL,
   contents         BYTEA NOT NULL,
   score            NUMERIC(7,3),
   autolearn_status VARCHAR(15) DEFAULT 'unavailable' NOT NULL
);
CREATE INDEX maia_mail_idx_received_date ON maia_mail(received_date);
CREATE INDEX maia_mail_idx_sender_email ON maia_mail(sender_email);
CREATE INDEX maia_mail_idx_subject ON maia_mail(subject);
CREATE INDEX maia_mail_idx_score ON maia_mail(score);
CREATE TABLE maia_mail_recipients (
   mail_id		INTEGER NOT NULL,
   recipient_id		INTEGER NOT NULL,
   type			CHAR(1) NOT NULL,
   token        CHAR(64) NOT NULL,
   PRIMARY KEY (mail_id, recipient_id)
);
CREATE UNIQUE INDEX token_idx ON maia_mail_recipients(token);
CREATE INDEX maia_mail_recipients_idx_type ON maia_mail_recipients(type);
CREATE INDEX maia_mail_recipients_idx_mail_id ON maia_mail_recipients(mail_id);
CREATE INDEX maia_mail_recipients_idx_recipient_id ON maia_mail_recipients(recipient_id);
CREATE TABLE maia_viruses (
   id			SERIAL PRIMARY KEY,
   virus_name		VARCHAR(255) NOT NULL UNIQUE,
   count		INTEGER DEFAULT '0' NOT NULL
);
CREATE UNIQUE INDEX maia_viruses_idx_virus_name ON maia_viruses(virus_name);
CREATE TABLE maia_virus_aliases (
   virus_id		INTEGER NOT NULL,
   virus_alias		VARCHAR(255) NOT NULL,
   PRIMARY KEY (virus_id, virus_alias)
);
CREATE TABLE maia_viruses_detected (
   mail_id		INTEGER NOT NULL,
   virus_id		INTEGER NOT NULL,
   PRIMARY KEY (mail_id, virus_id)
);
CREATE TABLE maia_sa_rules (
   id			SERIAL PRIMARY KEY,
   rule_name		VARCHAR(255) NOT NULL UNIQUE,
   rule_description	VARCHAR(255) DEFAULT '' NOT NULL,
   rule_score_0		NUMERIC(7,3) DEFAULT '1.0' NOT NULL,
   rule_score_1		NUMERIC(7,3) DEFAULT '1.0' NOT NULL,
   rule_score_2		NUMERIC(7,3) DEFAULT '1.0' NOT NULL,
   rule_score_3		NUMERIC(7,3) DEFAULT '1.0' NOT NULL,
   rule_count		INTEGER DEFAULT '0' NOT NULL
);
CREATE UNIQUE INDEX maia_sa_rules_idx_rule_name ON maia_sa_rules(rule_name);
CREATE TABLE maia_sa_rules_triggered (
   mail_id		INTEGER NOT NULL,
   rule_id		INTEGER NOT NULL,
   rule_score		NUMERIC(7,3) DEFAULT '0.0' NOT NULL,
   PRIMARY KEY (mail_id, rule_id)
);
CREATE TABLE maia_banned_attachments_found (
   mail_id		INTEGER NOT NULL,
   file_name		VARCHAR(255) NOT NULL,
   file_type		VARCHAR(20) DEFAULT 'Unknown' NOT NULL,
   PRIMARY KEY (mail_id, file_name)
);
CREATE TABLE maia_stats_history (
   id				SERIAL PRIMARY KEY,
   user_id			INTEGER NOT NULL,
   type				CHAR(1) DEFAULT 'H' NOT NULL,
   taken_at			TIMESTAMP NOT NULL,
   total_ham_items		INTEGER DEFAULT '0' NOT NULL,
   total_ham_size		BIGINT DEFAULT '0' NOT NULL,
   total_spam_items		INTEGER DEFAULT '0' NOT NULL,
   total_spam_size		BIGINT DEFAULT '0' NOT NULL,
   total_virus_items		INTEGER DEFAULT '0' NOT NULL,
   total_virus_size		BIGINT DEFAULT '0' NOT NULL,
   total_fp_items		INTEGER DEFAULT '0' NOT NULL,
   total_fp_size		BIGINT DEFAULT '0' NOT NULL,
   total_fn_items		INTEGER DEFAULT '0' NOT NULL,
   total_fn_size		BIGINT DEFAULT '0' NOT NULL,
   total_banned_file_items	INTEGER DEFAULT '0' NOT NULL,
   total_banned_file_size	BIGINT DEFAULT '0' NOT NULL,
   total_bad_header_items	INTEGER DEFAULT '0' NOT NULL,
   total_bad_header_size	BIGINT DEFAULT '0' NOT NULL,
   total_wl_items		INTEGER DEFAULT '0' NOT NULL,
   total_wl_size		BIGINT DEFAULT '0' NOT NULL,
   total_bl_items		INTEGER DEFAULT '0' NOT NULL,
   total_bl_size		BIGINT DEFAULT '0' NOT NULL,
   total_oversized_items	INTEGER DEFAULT '0' NOT NULL,
   total_oversized_size		BIGINT DEFAULT '0' NOT NULL
);
CREATE TABLE maia_themes (
  id        SERIAL PRIMARY KEY,
  name      VARCHAR(30) NOT NULL,
  path      VARCHAR(30) NOT NULL
);
CREATE TABLE maia_tokens (
id            SERIAL PRIMARY KEY,
token_system  VARCHAR(32) NOT NULL ,
token         CHAR(64) NOT NULL ,
data          bytea NOT NULL ,
expires       TIMESTAMP NOT NULL
);
CREATE UNIQUE INDEX token_system_key ON maia_tokens (token,token_system);
CREATE INDEX token_system ON maia_tokens ( token_system );
CREATE INDEX expires ON maia_tokens ( expires );
CREATE TABLE schema_info (
version INTEGER
);
INSERT INTO schema_info VALUES(15);
CREATE TABLE awl (
  username 	VARCHAR(100) NOT NULL DEFAULT '',
  email 	BYTEA NOT NULL DEFAULT '',
  ip 		VARCHAR(40) NOT NULL DEFAULT '',
  count 	BIGINT NOT NULL DEFAULT '0',
  totscore 	FLOAT NOT NULL DEFAULT '0',
  signedby  varchar(255) NOT NULL default '',
  lastupdate timestamp NOT NULL,
  PRIMARY KEY (username, email, signedby, ip)
);
CREATE FUNCTION awl_stamp() RETURNS trigger AS $awl_stamp$
   BEGIN
     NEW.lastupdate := current_timestamp;
     RETURN NEW;
   END;
 $awl_stamp$ LANGUAGE plpgsql;
CREATE TRIGGER awl_stamp BEFORE INSERT OR UPDATE ON awl
   FOR EACH ROW EXECUTE PROCEDURE awl_stamp();
CREATE TABLE bayes_expire (
  id 		INTEGER NOT NULL DEFAULT '0',
  runtime 	INTEGER NOT NULL DEFAULT '0'
) WITHOUT OIDS;
CREATE INDEX bayes_expire_idx1 ON bayes_expire (id);
CREATE TABLE bayes_global_vars (
  variable 	VARCHAR(30) NOT NULL DEFAULT '',
  value 	VARCHAR(200) NOT NULL DEFAULT '',
  PRIMARY KEY (variable)
) WITHOUT OIDS;
CREATE TABLE bayes_seen (
  id 		INTEGER NOT NULL DEFAULT '0',
  msgid 	VARCHAR(200) NOT NULL DEFAULT '',
  flag 		CHAR(1) NOT NULL DEFAULT '',
  PRIMARY KEY (id, msgid)
) WITHOUT OIDS;
CREATE TABLE bayes_token (
  id 		INTEGER NOT NULL DEFAULT '0',
  token 	BYTEA NOT NULL DEFAULT '',
  spam_count 	INTEGER NOT NULL DEFAULT '0',
  ham_count 	INTEGER NOT NULL DEFAULT '0',
  atime 	INTEGER NOT NULL DEFAULT '0',
  PRIMARY KEY (id, token)
) WITHOUT OIDS;
CREATE INDEX bayes_token_idx1 ON bayes_token (token);
CREATE TABLE bayes_vars (
  id 			SERIAL NOT NULL,
  username 		VARCHAR(200) NOT NULL DEFAULT '',
  spam_count 		INTEGER NOT NULL DEFAULT '0',
  ham_count 		INTEGER NOT NULL DEFAULT '0',
  token_count 		INTEGER NOT NULL DEFAULT '0',
  last_expire 		INTEGER NOT NULL DEFAULT '0',
  last_atime_delta 	INTEGER NOT NULL DEFAULT '0',
  last_expire_reduce 	INTEGER NOT NULL DEFAULT '0',
  oldest_token_age 	INTEGER NOT NULL DEFAULT '2147483647',
  newest_token_age 	INTEGER NOT NULL DEFAULT '0',
  PRIMARY KEY  (id)
) WITHOUT OIDS;
CREATE UNIQUE INDEX bayes_vars_idx1 ON bayes_vars (username);
CREATE OR REPLACE FUNCTION greatest_int (integer, integer)
 RETURNS INTEGER
 IMMUTABLE STRICT
 AS 'SELECT CASE WHEN $1 < $2 THEN $2 ELSE $1 END;'
 LANGUAGE SQL;
CREATE OR REPLACE FUNCTION least_int (integer, integer)
 RETURNS INTEGER
 IMMUTABLE STRICT
 AS 'SELECT CASE WHEN $1 < $2 THEN $1 ELSE $2 END;'
 LANGUAGE SQL;
CREATE OR REPLACE FUNCTION put_tokens(INTEGER,
                                      BYTEA[],
                                      INTEGER,
                                      INTEGER,
                                      INTEGER)
RETURNS VOID AS '
DECLARE
  inuserid      ALIAS FOR $1;
  intokenary    ALIAS FOR $2;
  inspam_count  ALIAS FOR $3;
  inham_count   ALIAS FOR $4;
  inatime       ALIAS FOR $5;
  _token BYTEA;
  new_tokens INTEGER := 0;
BEGIN
  for i in array_lower(intokenary, 1) .. array_upper(intokenary, 1)
  LOOP
    _token := intokenary[i];
    UPDATE bayes_token
       SET spam_count = greatest_int(spam_count + inspam_count, 0),
           ham_count = greatest_int(ham_count + inham_count, 0),
           atime = greatest_int(atime, inatime)
     WHERE id = inuserid
       AND token = _token;
    IF NOT FOUND THEN
      IF NOT (inspam_count < 0 OR inham_count < 0) THEN
        INSERT INTO bayes_token (id, token, spam_count, ham_count, atime)
        VALUES (inuserid, _token, inspam_count, inham_count, inatime);
        IF FOUND THEN
          new_tokens := new_tokens + 1;
        END IF;
      END IF;
    END IF;
  END LOOP;
  IF new_tokens > 0 AND inatime > 0 THEN
    UPDATE bayes_vars
       SET token_count = token_count + new_tokens,
           newest_token_age = greatest_int(newest_token_age, inatime),
           oldest_token_age = least_int(oldest_token_age, inatime)
     WHERE id = inuserid;
  ELSIF new_tokens > 0 AND NOT inatime > 0 THEN
    UPDATE bayes_vars
       SET token_count = token_count + new_tokens
     WHERE id = inuserid;
  ELSIF NOT new_tokens > 0 AND inatime > 0 THEN
    UPDATE bayes_vars
       SET newest_token_age = greatest_int(newest_token_age, inatime),
           oldest_token_age = least_int(oldest_token_age, inatime)
     WHERE id = inuserid;
  END IF;
  RETURN;
END;
' LANGUAGE 'plpgsql';
INSERT INTO policy VALUES (DEFAULT, 'Default', 'Y', 'Y', 'Y', 'Y', 'Y', 'Y', 'Y', 'Y', 'N', 'N', 'N', 'N', 'N', NULL, 999, 999, 999);
INSERT INTO users VALUES (DEFAULT, 0, 1, '@.', 1, 1);
INSERT INTO maia_users (id, user_name, primary_email_id, reminders, discard_ham) VALUES (DEFAULT, '@.', 1, 'N', 'Y');
INSERT INTO maia_domains (id, domain, routing_domain) VALUES (DEFAULT, '@.', '*');
INSERT INTO maia_config (id) VALUES (0);
UPDATE maia_languages SET installed = 'Y' WHERE abbreviation = 'en';
INSERT INTO maia_themes VALUES (1, 'Ocean Surf', 'ocean_surf');
INSERT INTO maia_themes VALUES (2, 'Desert Sand', 'desert_sand');
INSERT INTO bayes_global_vars VALUES ('VERSION', '3');
