# This file is part of Product Opener.
#
# Product Opener
# Copyright (C) 2011-2026 Association Open Food Facts
# Contact: contact@openfoodfacts.org
# Address: 21 rue des Iles, 94100 Saint-Maur des Fossés, France
#
# Product Opener is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as
# published by the Free Software Foundation, either version 3 of the
# License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <http://www.gnu.org/licenses/>.

=head1 NAME

ProductOpener::Brevo -add users' contact to the Brevo contact list.

=head1 DESCRIPTION

=cut

package ProductOpener::Brevo;
use ProductOpener::PerlStandards;
use ProductOpener::Config2;
use Exporter qw< import >;
use Log::Any qw($log);
use JSON;
use JSON::MaybeXS qw(is_bool);
use URI::Escape::XS qw/uri_escape/;
use Encode qw/encode_utf8/;
use HTTP::Request;

BEGIN {
	use vars qw(@ISA @EXPORT_OK %EXPORT_TAGS);
	@EXPORT_OK = qw(
		&add_contact_to_list
		$list_id
		$brevo_api_key
		&get_brevo_contact
		&create_brevo_contact
		&update_brevo_contact

	);
	%EXPORT_TAGS = (all => [@EXPORT_OK]);
}
use vars @EXPORT_OK;

use ProductOpener::Config qw/:all/;
use ProductOpener::HTTP qw/create_user_agent/;

use HTTP::Request::Common;

my $api_base_url = 'https://api.brevo.com/v3';

# Brevo API key
# We use a function to be able to override it for tests
sub get_brevo_api_key() {
	return $ProductOpener::Config2::brevo_api_key;
}
# Brevo list ID
sub get_list_id() {
	return $ProductOpener::Config2::list_id + 0;
}

sub add_contact_to_list ($email, $userid, $country, $language, $name) {
	my $brevo_api_key = get_brevo_api_key();
	my $list_id = get_list_id();
	# We need a Brevo key to use this API, otherwise we silently fails
	if (!$brevo_api_key) {
		$log->info("No Brevo key, no list subscription.") if $log->is_info();
		return -1;
	}
	# Brevo API endpoint for adding a contact to a list
	my $api_endpoint = '/contacts';

	my $ua = create_user_agent();

	# HTTP request headers
	my %headers = (
		'Accept' => 'application/json',
		'Content-Type' => 'application/json',
		'api-key' => $brevo_api_key,
	);

	# Note: attributes must correspond to https://my.brevo.com/lists/add-attributes
	my $contact_data = {

		email => $email,
		attributes => {
			NOM => $name,
			USERID => $userid,
			COUNTRY => $country,
			LANGUAGE => $language,
		},
		listIds => [$list_id],

	};

	my $json_data = encode_json($contact_data);

	my $request = POST("$api_base_url$api_endpoint", %headers, Content => $json_data);

	my $response = $ua->request($request);

	if ($response && $response->is_success) {
		$log->info("Contact added successfully! Response: " . $response->content) if $log->is_info();
		return 1;    # Contact added successfully
	}
	else {
		$log->error("Failed to add contact. Status: " . $response->status_line . ", Response: " . $response->content)
			if $log->is_error();
		return 0;    # Failed to add contact
	}

}

# Build the contact endpoint using an encoded email identifier.
sub _brevo_contact_endpoint ($email) {

	my $identifier = uri_escape(encode_utf8($email));

	return "/contacts/$identifier?identifierType=email_id";
}

# Send a contact request without exposing credentials or response content.
sub _brevo_contact_request ($method, $endpoint, $body_ref = undef) {

	my $api_key = get_brevo_api_key();

	if (not $api_key) {
		return {status => "not_configured"};
	}

	my $ua = create_user_agent(timeout => 10, max_redirect => 0);

	my $request = HTTP::Request->new($method, "$api_base_url$endpoint");

	$request->header(
		'Accept' => 'application/json',
		'api-key' => $api_key,
	);

	if (defined $body_ref) {
		$request->header('Content-Type' => 'application/json');
		$request->content(encode_json($body_ref));
	}

	my $response = eval {$ua->request($request)};

	if (not defined $response) {
		return {status => "unavailable"};
	}

	my $code = $response->code;

	if ($code == 404) {
		return {status => "not_found"};
	}

	if ($code == 429) {
		return {status => "rate_limited"};
	}

	if (($code >= 500) or ($code == 408) or ($code == 425)) {
		return {status => "unavailable"};
	}

	if ($code == 409) {
		return {status => "conflict"};
	}

	if (not $response->is_success) {
		return {status => "rejected"};
	}

	if ($method eq "GET") {

		if ($code != 200) {
			return {status => "invalid_response"};
		}

		my $contact_ref = eval {decode_json($response->content)};

		if (   (ref($contact_ref) ne "HASH")
			or (ref($contact_ref->{listIds}) ne "ARRAY")
			or (not is_bool($contact_ref->{emailBlacklisted})))
		{
			return {status => "invalid_response"};
		}

		my $unsubscribed_ref = $contact_ref->{listUnsubscribed} // [];

		if (ref($unsubscribed_ref) ne "ARRAY") {
			return {status => "invalid_response"};
		}

		foreach my $list_id (@{$contact_ref->{listIds}}, @{$unsubscribed_ref}) {
			if ((not defined $list_id) or ref($list_id) or ($list_id !~ /\A[1-9][0-9]*\z/)) {
				return {status => "invalid_response"};
			}
		}

		return {
			status => "ok",
			contact => {
				listIds => $contact_ref->{listIds},
				listUnsubscribed => $unsubscribed_ref,
				emailBlacklisted => $contact_ref->{emailBlacklisted},
			},
		};
	}

	if (   (($method eq "POST") and ($code != 201))
		or (($method eq "PUT") and ($code != 204)))
	{
		return {status => "invalid_response"};
	}

	return {status => "ok"};
}

=head2 get_brevo_contact ($email)

Retrieve the communication subscription state of a Brevo contact.

=cut

sub get_brevo_contact ($email) {

	return _brevo_contact_request("GET", _brevo_contact_endpoint($email));
}

=head2 create_brevo_contact ($email, $list_ids_ref)

Create a contact with the specified list memberships.

=cut

sub create_brevo_contact ($email, $list_ids_ref) {

	return _brevo_contact_request(
		"POST",
		"/contacts",
		{
			email => $email,
			listIds => [map {$_ + 0} @{$list_ids_ref}],
			updateEnabled => JSON::false,
		}
	);
}

=head2 update_brevo_contact ($email, $add_list_ids_ref, $remove_list_ids_ref)

Update selected list memberships without changing other contact preferences.

=cut

sub update_brevo_contact ($email, $add_list_ids_ref, $remove_list_ids_ref) {

	my $body_ref = {};

	if (@{$add_list_ids_ref}) {
		$body_ref->{listIds} = [map {$_ + 0} @{$add_list_ids_ref}];
	}

	if (@{$remove_list_ids_ref}) {
		$body_ref->{unlinkListIds} = [map {$_ + 0} @{$remove_list_ids_ref}];
	}

	if (not keys %{$body_ref}) {
		return {status => "ok"};
	}

	return _brevo_contact_request("PUT", _brevo_contact_endpoint($email), $body_ref);
}

1;

