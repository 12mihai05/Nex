ALTER TABLE `release_subscriptions` ADD `delivered_json` text DEFAULT '[]' NOT NULL;
--> statement-breakpoint
ALTER TABLE `release_subscriptions` ADD `fulfilled` integer DEFAULT false NOT NULL;
--> statement-breakpoint
ALTER TABLE `release_subscriptions` ADD `revision` integer DEFAULT 0 NOT NULL;
--> statement-breakpoint
UPDATE release_subscriptions
SET delivered_json = (
  SELECT json_group_array(event_key)
  FROM release_notifications
  WHERE subscription_id = release_subscriptions.id
);
--> statement-breakpoint
-- Digital has a single event. Cinema gets one reconciliation of announced returns.
UPDATE release_subscriptions
SET enabled = 0, fulfilled = enabled
WHERE kind = 'digital' AND delivered_json <> '[]';
