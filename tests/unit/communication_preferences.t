use ProductOpener::PerlStandards;

use Test2::V0;
use JSON::MaybeXS qw(decode_json);
use ProductOpener::CommunicationPreferences
	qw/validate_communication_preferences_patch build_communication_topic_registry get_communication_topic_registry/;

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

my @registry_cases = (
	{
		desc => 'No topics configured',
		expected => {},
	},
	{
		desc => 'Preserve legacy newsletter configuration',
		newsletter => 123,
		expected => {newsletter => 123},
	},
	{
		desc => 'Additional communication topic',
		newsletter => 123,
		additional => '{"donations":456}',
		expected => {newsletter => 123, donations => 456},
	},
	{
		desc => 'Newsletter cannot be overridden',
		newsletter => 123,
		additional => '{"newsletter":456}',
	},
	{
		desc => 'Duplicate list mapping',
		newsletter => 123,
		additional => '{"donations":123}',
	},
	{
		desc => 'Invalid list ID',
		additional => '{"donations":0}',
	},
	{
		desc => 'Invalid boolean list ID',
		additional => '{"donations":true}',
	},
	{
		desc => 'Invalid topic identifier',
		additional => '{"invalid-topic":456}',
	},
	{
		desc => 'Malformed JSON configuration',
		additional => 'invalid json',
	},
	{
		desc => 'Non-object configuration',
		additional => '[]',
	},
);

foreach my $case_ref (@registry_cases) {

	my ($registry_ref, $error) = build_communication_topic_registry($case_ref->{newsletter}, $case_ref->{additional});

	is($registry_ref, $case_ref->{expected}, $case_ref->{desc});

	is(
		$error,
		defined $case_ref->{expected} ? undef : "invalid_topic_configuration",
		"$case_ref->{desc} - error status"
	);
}

{
	local $ProductOpener::Config2::list_id = 123;
	local $ProductOpener::Config2::communication_topic_list_ids = '{"api_updates":456}';

	my ($registry_ref, $error) = get_communication_topic_registry();

	is($registry_ref, {newsletter => 123, api_updates => 456}, 'Read deployment configuration');
	is($error, undef, 'Valid deployment configuration');
}

done_testing();
