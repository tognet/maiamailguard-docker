-- Maia 1.0's own schema for mysql (maia-mysql.sql of about 2010 to 2014, schema
-- version 15), without its comments and its lists of languages and of
-- SpamAssassin's rules: for tests/old-database.sh. License: GPL, as Maia's.
CREATE TABLE users (
  id			int unsigned NOT NULL auto_increment,
  priority		int          DEFAULT '7' NOT NULL,
  policy_id		int unsigned DEFAULT '1' NOT NULL,
  email			varbinary(255) NOT NULL,
  maia_user_id		int unsigned NOT NULL,
  maia_domain_id	int unsigned NOT NULL,
  PRIMARY KEY (id),
  UNIQUE email (email),
  INDEX users_idx_maia_user_id (maia_user_id)
) ENGINE=InnoDB;
CREATE TABLE mailaddr (
  id                   int unsigned NOT NULL auto_increment,
  priority             int          DEFAULT '7' NOT NULL,
  email                varbinary(255) NOT NULL,
  PRIMARY KEY (id),
  UNIQUE email (email)
) ENGINE=InnoDB;
CREATE TABLE wblist (
  rid                  int unsigned NOT NULL,
  sid                  int unsigned NOT NULL,
  wb                   char(1) NOT NULL,
  PRIMARY KEY (rid,sid)
) ENGINE=InnoDB;
CREATE TABLE policy (
  id                   int unsigned NOT NULL auto_increment,
  policy_name          varchar(255),
  virus_lover          char(1) DEFAULT 'Y',
  spam_lover           char(1) DEFAULT 'Y',
  banned_files_lover   char(1) DEFAULT 'Y',
  bad_header_lover     char(1) DEFAULT 'Y',
  bypass_virus_checks  char(1) DEFAULT 'Y',
  bypass_spam_checks   char(1) DEFAULT 'Y',
  bypass_banned_checks char(1) DEFAULT 'Y',
  bypass_header_checks char(1) DEFAULT 'Y',
  discard_viruses      char(1) DEFAULT 'N',
  discard_spam         char(1) DEFAULT 'N',
  discard_banned_files char(1) DEFAULT 'N',
  discard_bad_headers  char(1) DEFAULT 'N',
  spam_modifies_subj   char(1) DEFAULT 'N',
  spam_quarantine_to   varchar(64) DEFAULT NULL,
  spam_tag_level       float DEFAULT '999',
  spam_tag2_level      float DEFAULT '999',
  spam_kill_level      float DEFAULT '999',
  PRIMARY KEY (id)
) ENGINE=InnoDB;
CREATE TABLE maia_config (
   id					int unsigned NOT NULL,
   enable_user_autocreation		char(1) DEFAULT 'N' NOT NULL,
   enable_false_negative_management	char(1) DEFAULT 'Y' NOT NULL,
   enable_stats_tracking		char(1) DEFAULT 'Y' NOT NULL,
   enable_virus_scanning		char(1) DEFAULT 'Y' NOT NULL,
   enable_spam_filtering		char(1) DEFAULT 'Y' NOT NULL,
   enable_banned_files_checking		char(1) DEFAULT 'Y' NOT NULL,
   enable_bad_header_checking		char(1) DEFAULT 'Y' NOT NULL,
   enable_charts			char(1) DEFAULT 'N' NOT NULL,
   enable_spamtraps			char(1) DEFAULT 'N' NOT NULL,
   enable_stats_reporting		char(1) DEFAULT 'N' NOT NULL,
   enable_address_linking		char(1) DEFAULT 'Y' NOT NULL,
   enable_privacy_invasion              char(1) DEFAULT 'N' NOT NULL,
   enable_username_changes              char(1) DEFAULT 'Y' NOT NULL,
   internal_auth			char(1) DEFAULT 'N' NOT NULL,
   system_default_user_is_local         char(1) DEFAULT 'Y' NOT NULL,
   user_virus_scanning                  char(1) DEFAULT 'Y' NOT NULL,
   user_spam_filtering                  char(1) DEFAULT 'Y' NOT NULL,
   user_banned_files_checking           char(1) DEFAULT 'Y' NOT NULL,
   user_bad_header_checking             char(1) DEFAULT 'Y' NOT NULL,
   admin_email				varchar(255),
   expiry_period			int unsigned DEFAULT '30',
   ham_cache_expiry_period		int unsigned DEFAULT '5',
   reminder_threshold_count		int unsigned DEFAULT '100',
   reminder_threshold_size		int unsigned DEFAULT '500000',
   reminder_template_file		varchar(255) DEFAULT 'reminder.tpl',
   reminder_login_url			varchar(255),
   newuser_template_file		varchar(255) DEFAULT 'newuser.tpl',
   smtp_server				varchar(255) DEFAULT 'localhost',
   smtp_port				int unsigned DEFAULT '10025',
   currency_label			varchar(15) DEFAULT '$',
   bandwidth_cost			float DEFAULT '0.0' NOT NULL,
   chart_ham_colour			varchar(32) DEFAULT '#DDDDB7',
   chart_spam_colour			varchar(32) DEFAULT '#FFAAAA',
   chart_virus_colour			varchar(32) DEFAULT '#CCFFCC',
   chart_fp_colour			varchar(32) DEFAULT '#C4CA73',
   chart_fn_colour			varchar(32) DEFAULT '#FF7575',
   chart_suspected_ham_colour		varchar(32) DEFAULT '#FFFFB7',
   chart_suspected_spam_colour		varchar(32) DEFAULT '#FFCCCC',
   chart_wl_colour			varchar(32) DEFAULT '#eeeeee',
   chart_bl_colour			varchar(32) DEFAULT '#888888',
   chart_background_colour		varchar(32) DEFAULT '#B0ECFF',
   chart_font_colour			varchar(32) DEFAULT '#3D3D50',
   chart_autogeneration_interval	int unsigned DEFAULT '60',
   banner_title				varchar(255) DEFAULT 'Maia Mailguard',
   use_icons				char(1) DEFAULT 'Y' NOT NULL,
   use_logo				char(1) DEFAULT 'Y' NOT NULL,
   logo_url				varchar(255) DEFAULT 'http://www.maiamailguard.com/',
   logo_file				varchar(255) DEFAULT 'images/maia-logotoolbar.gif',
   logo_alt_text			varchar(255) DEFAULT 'Maia Mailguard Home Page',
   virus_info_url			varchar(255) DEFAULT 'http://www.google.com/search?q=%%VIRUSNAME%%+virus+information',
   virus_lookup				varchar(20) DEFAULT 'google',
   primary_report_server		varchar(255) DEFAULT 'maia.renaissoft.com',
   primary_report_port			int unsigned DEFAULT '443',
   secondary_report_server		varchar(255),
   secondary_report_port		int unsigned DEFAULT '443',
   reporter_sitename			varchar(255),
   reporter_username			varchar(50),
   reporter_password			varchar(50),
   size_limit				int unsigned DEFAULT '1000000',
   oversize_policy			char(1) DEFAULT 'B' NOT NULL,
   sa_score_set				int unsigned DEFAULT '0' NOT NULL,
   key_file				varchar(255) DEFAULT 'blowfish.key',
   PRIMARY KEY (id)
) ENGINE=InnoDB;
CREATE TABLE maia_languages (
   id			int unsigned NOT NULL auto_increment,
   language_name	varchar(100) NOT NULL,
   abbreviation		char(2) NOT NULL,
   installed		char(1) DEFAULT 'N' NOT NULL,
   PRIMARY KEY (id),
   UNIQUE abbreviation (abbreviation)
) ENGINE=InnoDB;
CREATE TABLE maia_users (
   id				int unsigned NOT NULL auto_increment,
   user_name			varchar(255) NOT NULL,
   user_level			char(1) DEFAULT 'U' NOT NULL,
   reminders            	char(1) DEFAULT 'Y' NOT NULL,
   charts               	char(1) DEFAULT 'N' NOT NULL,
   primary_email_id		int unsigned DEFAULT '0' NOT NULL,
   language			varchar(10) DEFAULT 'en' NOT NULL,
   charset			varchar(20) DEFAULT 'ISO-8859-1' NOT NULL,
   spamtrap			char(1) DEFAULT 'N' NOT NULL,
   password			varchar(32),
   auto_whitelist		char(1) DEFAULT 'Y' NOT NULL,
   items_per_page		int unsigned DEFAULT '50' NOT NULL,
   spam_quarantine_sort		char(2) DEFAULT 'XA' NOT NULL,
   virus_quarantine_sort	char(2) DEFAULT 'DA' NOT NULL,
   header_quarantine_sort	char(2) DEFAULT 'DA' NOT NULL,
   attachment_quarantine_sort	char(2) DEFAULT 'DA' NOT NULL,
   ham_cache_sort		char(2) DEFAULT 'XD' NOT NULL,
   discard_ham			char(1) DEFAULT 'N' NOT NULL,
   theme_id             int unsigned DEFAULT '1' NOT NULL,
   quarantine_digest_interval  int unsigned DEFAULT '0' NOT NULL,
   last_digest_sent   datetime,
   truncate_subject  int unsigned DEFAULT '20' NOT NULL,
   truncate_email    int unsigned DEFAULT '20' NOT NULL,
   PRIMARY KEY (id),
   UNIQUE user_name (user_name),
   UNIQUE primary_email_idx (primary_email_id),
   KEY theme_id (theme_id)
) ENGINE=InnoDB;
CREATE TABLE maia_domains (
   id				int unsigned NOT NULL auto_increment,
   domain			varchar(255) NOT NULL,
   reminders			char(1) DEFAULT 'N' NOT NULL,
   charts			char(1) DEFAULT 'N' NOT NULL,
   enable_user_autocreation	char(1) DEFAULT 'Y' NOT NULL,
   language			varchar(10) DEFAULT 'en' NOT NULL,
   charset			varchar(20) DEFAULT 'ISO-8859-1' NOT NULL,
   routing_domain               varchar(255) DEFAULT '' NOT NULL,
   transport                    varchar(255) DEFAULT ':' NOT NULL,
   PRIMARY KEY (id),
   UNIQUE domain (domain)
) ENGINE=InnoDB;
CREATE INDEX maia_domains_idx_routing_domain ON maia_domains(routing_domain);
CREATE TABLE maia_domain_admins (
   domain_id		int unsigned NOT NULL,
   admin_id		int unsigned NOT NULL,
   PRIMARY KEY (domain_id, admin_id)
) ENGINE=InnoDB;
CREATE TABLE maia_stats (
   user_id		int unsigned NOT NULL,
   oldest_suspected_ham_date	datetime,
   newest_suspected_ham_date	datetime,
   smallest_suspected_ham_size	int unsigned DEFAULT '0' NOT NULL,
   largest_suspected_ham_size	int unsigned DEFAULT '0' NOT NULL,
   total_suspected_ham_size	bigint unsigned DEFAULT '0' NOT NULL,
   lowest_suspected_ham_score	float DEFAULT '0.0' NOT NULL,
   highest_suspected_ham_score	float DEFAULT '0.0' NOT NULL,
   total_suspected_ham_score	float DEFAULT '0.0' NOT NULL,
   total_suspected_ham_items	int unsigned DEFAULT '0' NOT NULL,
   oldest_ham_date	datetime,
   newest_ham_date	datetime,
   smallest_ham_size	int unsigned DEFAULT '0' NOT NULL,
   largest_ham_size	int unsigned DEFAULT '0' NOT NULL,
   total_ham_size	bigint unsigned DEFAULT '0' NOT NULL,
   lowest_ham_score	float DEFAULT '0.0' NOT NULL,
   highest_ham_score	float DEFAULT '0.0' NOT NULL,
   total_ham_score	float DEFAULT '0.0' NOT NULL,
   total_ham_items	int unsigned DEFAULT '0' NOT NULL,
   oldest_wl_date	datetime,
   newest_wl_date	datetime,
   smallest_wl_size	int unsigned DEFAULT '0' NOT NULL,
   largest_wl_size	int unsigned DEFAULT '0' NOT NULL,
   total_wl_size	bigint unsigned DEFAULT '0' NOT NULL,
   total_wl_items	int unsigned DEFAULT '0' NOT NULL,
   oldest_bl_date	datetime,
   newest_bl_date	datetime,
   smallest_bl_size	int unsigned DEFAULT '0' NOT NULL,
   largest_bl_size	int unsigned DEFAULT '0' NOT NULL,
   total_bl_size	bigint unsigned DEFAULT '0' NOT NULL,
   total_bl_items	int unsigned DEFAULT '0' NOT NULL,
   oldest_suspected_spam_date	datetime,
   newest_suspected_spam_date	datetime,
   smallest_suspected_spam_size	int unsigned DEFAULT '0' NOT NULL,
   largest_suspected_spam_size	int unsigned DEFAULT '0' NOT NULL,
   total_suspected_spam_size	bigint unsigned DEFAULT '0' NOT NULL,
   lowest_suspected_spam_score	float DEFAULT '0.0' NOT NULL,
   highest_suspected_spam_score	float DEFAULT '0.0' NOT NULL,
   total_suspected_spam_score	float DEFAULT '0.0' NOT NULL,
   total_suspected_spam_items	int unsigned DEFAULT '0' NOT NULL,
   oldest_fp_date	datetime,
   newest_fp_date	datetime,
   smallest_fp_size	int unsigned DEFAULT '0' NOT NULL,
   largest_fp_size	int unsigned DEFAULT '0' NOT NULL,
   total_fp_size	bigint unsigned DEFAULT '0' NOT NULL,
   lowest_fp_score	float DEFAULT '0.0' NOT NULL,
   highest_fp_score	float DEFAULT '0.0' NOT NULL,
   total_fp_score	float DEFAULT '0.0' NOT NULL,
   total_fp_items	int unsigned DEFAULT '0' NOT NULL,
   oldest_fn_date	datetime,
   newest_fn_date	datetime,
   smallest_fn_size	int unsigned DEFAULT '0' NOT NULL,
   largest_fn_size	int unsigned DEFAULT '0' NOT NULL,
   total_fn_size	bigint unsigned DEFAULT '0' NOT NULL,
   lowest_fn_score	float DEFAULT '0.0' NOT NULL,
   highest_fn_score	float DEFAULT '0.0' NOT NULL,
   total_fn_score	float DEFAULT '0.0' NOT NULL,
   total_fn_items	int unsigned DEFAULT '0' NOT NULL,
   oldest_spam_date	datetime,
   newest_spam_date	datetime,
   smallest_spam_size	int unsigned DEFAULT '0' NOT NULL,
   largest_spam_size	int unsigned DEFAULT '0' NOT NULL,
   total_spam_size	bigint unsigned DEFAULT '0' NOT NULL,
   lowest_spam_score	float DEFAULT '0.0' NOT NULL,
   highest_spam_score	float DEFAULT '0.0' NOT NULL,
   total_spam_score	float DEFAULT '0.0' NOT NULL,
   total_spam_items	int unsigned DEFAULT '0' NOT NULL,
   oldest_virus_date	datetime,
   newest_virus_date	datetime,
   smallest_virus_size	int unsigned DEFAULT '0' NOT NULL,
   largest_virus_size	int unsigned DEFAULT '0' NOT NULL,
   total_virus_size	bigint unsigned DEFAULT '0' NOT NULL,
   total_virus_items	int unsigned DEFAULT '0' NOT NULL,
   oldest_bad_header_date	datetime,
   newest_bad_header_date	datetime,
   smallest_bad_header_size	int unsigned DEFAULT '0' NOT NULL,
   largest_bad_header_size	int unsigned DEFAULT '0' NOT NULL,
   total_bad_header_size	bigint unsigned DEFAULT '0' NOT NULL,
   total_bad_header_items	int unsigned DEFAULT '0' NOT NULL,
   oldest_banned_file_date	datetime,
   newest_banned_file_date	datetime,
   smallest_banned_file_size	int unsigned DEFAULT '0' NOT NULL,
   largest_banned_file_size	int unsigned DEFAULT '0' NOT NULL,
   total_banned_file_size	bigint unsigned DEFAULT '0' NOT NULL,
   total_banned_file_items	int unsigned DEFAULT '0' NOT NULL,
   oldest_oversized_date	datetime,
   newest_oversized_date	datetime,
   smallest_oversized_size	int unsigned DEFAULT '0' NOT NULL,
   largest_oversized_size	int unsigned DEFAULT '0' NOT NULL,
   total_oversized_size		bigint unsigned DEFAULT '0' NOT NULL,
   total_oversized_items	int unsigned DEFAULT '0' NOT NULL,
   PRIMARY KEY (user_id)
) ENGINE=InnoDB;
CREATE TABLE maia_mail (
   id               int unsigned NOT NULL auto_increment,
   received_date    datetime NOT NULL,
   size             int unsigned NOT NULL,
   sender_email     varbinary(255) NOT NULL,
   envelope_to      blob NOT NULL,
   subject          varchar(255) NOT NULL COLLATE utf8_unicode_ci,
   contents         longblob NOT NULL,
   score            float,
   autolearn_status varchar(15) NOT NULL DEFAULT 'unavailable',
   PRIMARY KEY (id)
) ENGINE=InnoDB;
CREATE INDEX maia_mail_idx_received_date ON maia_mail(received_date);
CREATE INDEX maia_mail_idx_sender_email ON maia_mail(sender_email);
CREATE INDEX maia_mail_idx_subject ON maia_mail(subject);
CREATE INDEX maia_mail_idx_score ON maia_mail(score);
CREATE TABLE maia_mail_recipients (
   mail_id      int unsigned NOT NULL,
   recipient_id int unsigned NOT NULL,
   type         char(1) NOT NULL,
   token        char(64) NOT NULL,
   PRIMARY KEY (mail_id, recipient_id),
 UNIQUE token_system_idx ( token ),
 INDEX maia_mail_recipients_idx_type ( type ),
 INDEX maia_mail_recipients_idx_recipient_id ( recipient_id )
) ENGINE=InnoDB;
CREATE TABLE maia_viruses (
   id			int unsigned NOT NULL auto_increment,
   virus_name		varchar(255) NOT NULL,
   count		int unsigned DEFAULT '0' NOT NULL,
   PRIMARY KEY (id),
   UNIQUE virus_name (virus_name)
) ENGINE=InnoDB;
CREATE TABLE maia_virus_aliases (
   virus_id		int unsigned NOT NULL,
   virus_alias		varchar(255) NOT NULL,
   PRIMARY KEY (virus_id, virus_alias)
) ENGINE=InnoDB;
CREATE TABLE maia_viruses_detected (
   mail_id		int unsigned NOT NULL,
   virus_id		int unsigned NOT NULL,
   PRIMARY KEY (mail_id, virus_id)
) ENGINE=InnoDB;
CREATE TABLE maia_sa_rules (
   id			int unsigned NOT NULL auto_increment,
   rule_name		varchar(255) NOT NULL,
   rule_description	varchar(255) DEFAULT '' NOT NULL,
   rule_score_0		float DEFAULT '1.0' NOT NULL,
   rule_score_1		float DEFAULT '1.0' NOT NULL,
   rule_score_2		float DEFAULT '1.0' NOT NULL,
   rule_score_3		float DEFAULT '1.0' NOT NULL,
   rule_count		int unsigned DEFAULT '0' NOT NULL,
   PRIMARY KEY (id),
   UNIQUE rule_name (rule_name)
) ENGINE=InnoDB;
CREATE TABLE maia_sa_rules_triggered (
   mail_id		int unsigned NOT NULL,
   rule_id		int unsigned NOT NULL,
   rule_score		float default '0.0' NOT NULL,
   PRIMARY KEY (mail_id, rule_id)
) ENGINE=InnoDB;
CREATE TABLE maia_banned_attachments_found (
   mail_id		int unsigned NOT NULL,
   file_name		varchar(255) NOT NULL,
   file_type		varchar(20) DEFAULT 'Unknown' NOT NULL,
   PRIMARY KEY (mail_id, file_name)
) ENGINE=InnoDB;
CREATE TABLE maia_stats_history (
   id				int unsigned NOT NULL auto_increment,
   user_id			int unsigned NOT NULL,
   type				char(1) DEFAULT 'H' NOT NULL,
   taken_at			datetime NOT NULL,
   total_ham_items		int unsigned DEFAULT '0' NOT NULL,
   total_ham_size		bigint unsigned DEFAULT '0' NOT NULL,
   total_spam_items		int unsigned DEFAULT '0' NOT NULL,
   total_spam_size		bigint unsigned DEFAULT '0' NOT NULL,
   total_virus_items		int unsigned DEFAULT '0' NOT NULL,
   total_virus_size		bigint unsigned DEFAULT '0' NOT NULL,
   total_fp_items		int unsigned DEFAULT '0' NOT NULL,
   total_fp_size		bigint unsigned DEFAULT '0' NOT NULL,
   total_fn_items		int unsigned DEFAULT '0' NOT NULL,
   total_fn_size		bigint unsigned DEFAULT '0' NOT NULL,
   total_banned_file_items	int unsigned DEFAULT '0' NOT NULL,
   total_banned_file_size	bigint unsigned DEFAULT '0' NOT NULL,
   total_bad_header_items	int unsigned DEFAULT '0' NOT NULL,
   total_bad_header_size	bigint unsigned DEFAULT '0' NOT NULL,
   total_wl_items		int unsigned DEFAULT '0' NOT NULL,
   total_wl_size		bigint unsigned DEFAULT '0' NOT NULL,
   total_bl_items		int unsigned DEFAULT '0' NOT NULL,
   total_bl_size		bigint unsigned DEFAULT '0' NOT NULL,
   total_oversized_items	int unsigned DEFAULT '0' NOT NULL,
   total_oversized_size		bigint unsigned DEFAULT '0' NOT NULL,
   PRIMARY KEY (id)
) ENGINE=InnoDB;
CREATE TABLE maia_themes (
  id        int(10) unsigned NOT NULL auto_increment,
  name      varchar(30) NOT NULL,
  path      varchar(30) NOT NULL,
  PRIMARY KEY (id)
) ENGINE=InnoDB;
CREATE TABLE maia_tokens (
id            INT UNSIGNED NOT NULL AUTO_INCREMENT ,
token_system  VARCHAR( 32 ) NOT NULL ,
token         CHAR( 64 ) NOT NULL ,
data          BLOB NOT NULL ,
expires       DATETIME NOT NULL ,
PRIMARY KEY ( id ),
UNIQUE token ( token, token_system ),
INDEX token_system ( token_system ),
INDEX expires (expires)
) ENGINE=InnoDB;
CREATE TABLE schema_info (
version int(11)
) ENGINE=InnoDB;
INSERT INTO schema_info VALUES(15);
CREATE TABLE awl (
  username      varchar(100) NOT NULL default '',
  email         varbinary(255) NOT NULL default '',
  ip            varchar(40) NOT NULL default '',
  count         int(11) default '0',
  totscore      float NOT NULL default '0',
  signedby      varchar(255) NOT NULL default '',
  lastupdate    timestamp NOT NULL default CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (username, email, signedby, ip)
) ENGINE=InnoDB;
CREATE TABLE bayes_expire (
  id            int(11) NOT NULL default '0',
  runtime       int(11) NOT NULL default '0',
  KEY bayes_expire_idx1 (id)
) ENGINE=InnoDB;
CREATE TABLE bayes_global_vars (
  variable      varchar(30) NOT NULL default '',
  value         varchar(200) NOT NULL default '',
  PRIMARY KEY (variable)
) ENGINE=InnoDB;
CREATE TABLE bayes_seen (
  id            int(11) NOT NULL default '0',
  msgid         varchar(200) binary NOT NULL default '',
  flag          char(1) NOT NULL default '',
  PRIMARY KEY (id, msgid)
) ENGINE=InnoDB;
CREATE TABLE bayes_token (
  id            int(11) NOT NULL default '0',
  token         binary(5) NOT NULL default '',
  spam_count    int(11) NOT NULL default '0',
  ham_count     int(11) NOT NULL default '0',
  atime         int(11) NOT NULL default '0',
  PRIMARY KEY (id, token),
  INDEX bayes_token_idx1 (id, atime)
) ENGINE=InnoDB;
CREATE TABLE bayes_vars (
  id                    int(11) NOT NULL AUTO_INCREMENT,
  username              varchar(200) NOT NULL default '',
  spam_count            int(11) NOT NULL default '0',
  ham_count             int(11) NOT NULL default '0',
  token_count           int(11) NOT NULL default '0',
  last_expire           int(11) NOT NULL default '0',
  last_atime_delta      int(11) NOT NULL default '0',
  last_expire_reduce    int(11) NOT NULL default '0',
  oldest_token_age      int(11) NOT NULL default '2147483647',
  newest_token_age      int(11) NOT NULL default '0',
  PRIMARY KEY (id),
  UNIQUE bayes_vars_idx1 (username)
) ENGINE=InnoDB;
INSERT INTO policy VALUES (1, 'Default', 'Y', 'Y', 'Y', 'Y', 'Y', 'Y', 'Y', 'Y', 'N', 'N', 'N', 'N', 'N', NULL, 999, 999, 999);
INSERT INTO users VALUES (1, 0, 1, '@.', 1, 1);
INSERT INTO maia_users (user_name, primary_email_id, reminders, discard_ham) VALUES ('@.', 1, 'N', 'Y');
INSERT INTO maia_domains (domain, routing_domain) VALUES ('@.', '*');
INSERT INTO maia_config (id) VALUES (0);
UPDATE maia_languages SET installed = 'Y' WHERE abbreviation = 'en';
INSERT INTO maia_themes VALUES (1, 'Ocean Surf', 'ocean_surf');
INSERT INTO maia_themes VALUES (2, 'Desert Sand', 'desert_sand');
INSERT INTO bayes_global_vars VALUES ('VERSION', '3');
