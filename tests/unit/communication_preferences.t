use ProductOpener::PerlStandards;

use Test2::V0;
use JSON::MaybeXS qw(decode_json);
use ProductOpener::CommunicationPreferences qw/validate_communication_preferences_patch/;

my $configured_topics_ref = {
	newsletter => 1,
	donations => 1,
	api_updates => 1,
};

my @cases = (
	['{"topics":{"newsletter":true}}', undef],
	['{"topics":{"newsletter":false}}', undef],
	['{"topics":{"newsletter":true,"donations":false}}', undef],
	['{"topics":{"newsletter":1}}', "invalid_type_must_be_boolean"],
	['{"topics":{"newsletter":0}}', "invalid_type_must_be_boolean"],
	['{"topics":{"newsletter":"true"}}', "invalid_type_must_be_boolean"],
	['{"topics":{"newsletter":null}}', "invalid_type_must_be_boolean"],
	['{"topics":{"newsletter":[]}}', "invalid_type_must_be_boolean"],
	['{"topics":{"unknown":true}}', "unknown_communication_topic"],
	['{"topics":[]}', "invalid_type_must_be_object"],
	['{"topics":null}', "invalid_type_must_be_object"],
	['{"topics":{}}', "empty_preferences_update"],
	['{}', "empty_preferences_update"],
	['[]', "invalid_type_must_be_object"],
	['{"email":"another@example.com"}', "unknown_communication_preference"],
	['{"unsubscribe_all":true}', undef],
	['{"unsubscribe_all":false}', "invalid_unsubscribe_all"],
	['{"unsubscribe_all":1}', "invalid_unsubscribe_all"],
	['{"unsubscribe_all":true,"topics":{"newsletter":true}}', "conflicting_preferences_update"],
);

foreach my $case_ref (@cases) {
	my ($json, $expected_error) = @{$case_ref};

	my $patch_ref = decode_json($json);
	my $error_ref = validate_communication_preferences_patch($patch_ref, $configured_topics_ref);

	is(defined $error_ref ? $error_ref->{id} : undef, $expected_error, $json);
}

my $patch_ref = decode_json('{"topics":{"newsletter":false}}');

validate_communication_preferences_patch($patch_ref, $configured_topics_ref);

is($patch_ref, decode_json('{"topics":{"newsletter":false}}'), 'Validation preserves the original partial update');

done_testing();
