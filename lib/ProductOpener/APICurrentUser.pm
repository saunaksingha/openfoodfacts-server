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

ProductOpener::APICurrentUser - API for accessing current user data

=head1 DESCRIPTION

This module implements API V3 operations for the current authenticated user,
including permissions and communication preferences.

Authentication is performed by the existing request initialization pipeline
before the API handler is called.

=cut

package ProductOpener::APICurrentUser;

use ProductOpener::PerlStandards;
use Exporter qw< import >;

use Log::Any qw($log);

BEGIN {
	use vars qw(@ISA @EXPORT_OK %EXPORT_TAGS);
	@EXPORT_OK = qw(
		&read_current_user_permissions_api
		&current_user_api
	);    # symbols to export on request
	%EXPORT_TAGS = (all => [@EXPORT_OK]);
}

use vars @EXPORT_OK;

use ProductOpener::Users qw/%User/;
use ProductOpener::API qw/add_error/;

use JSON::MaybeXS qw(is_bool);
use ProductOpener::Auth qw/get_oidc_implementation_level/;
use ProductOpener::HTTP qw/get_http_request_header set_http_response_header/;
use ProductOpener::Keycloak ();
use ProductOpener::CommunicationPreferences qw(
	get_communication_preferences
	update_communication_preferences
);

=head2 read_current_user_permissions_api ( $request_ref )

Process API V3 GET /api/v3/current-user/permissions requests.

Returns the authenticated user's permissions including moderator and admin flags.
Requires a valid Keycloak Bearer token in the Authorization header.

=head3 Parameters

=head4 $request_ref (input)

Reference to the request object. Must have $request_ref->{oidc_user_id} set
by process_auth_header() prior to this call.

=head3 Response

On success:
  {
    "status": "success",
    "user": {
      "userid":    "swastik",
      "name":      "Swastik Panigrahi",
      "moderator": 0,
      "admin":     0
    }
  }

On error (not authenticated): HTTP 401 with error details
On error (invalid sub-action): HTTP 404 with error details

=cut

sub read_current_user_permissions_api ($request_ref) {

	$log->debug("read_current_user_permissions_api - start", {request => $request_ref}) if $log->is_debug();

	my $response_ref = $request_ref->{api_response};

	# Validate the sub-action: only "permissions" is currently supported.
	my $sub_action = $request_ref->{current_user_sub_action} // '';
	if ($sub_action ne 'permissions') {
		$log->info("read_current_user_permissions_api - invalid sub-action", {sub_action => $sub_action})
			if $log->is_info();
		add_error(
			$response_ref,
			{
				message => {id => "invalid_api_action"},
				field => {id => "api_action", value => $sub_action},
				impact => {id => "failure"},
			}
		);
		return;
	}

	# By the time this handler runs, init_user() in Display.pm has already:
	# 1. Picked up oidc_user_id (set by process_auth_header() from the Bearer token)
	# 2. Called retrieve_user() to load the user from the .sto file
	# 3. Set $request_ref->{user_id}, $request_ref->{moderator}, $request_ref->{admin}
	#
	# So we use those fields directly, avoiding a redundant retrieve_user() call.

	my $user_id = $request_ref->{user_id};

	unless (defined $user_id) {
		$log->info("read_current_user_permissions_api - no authenticated user", {}) if $log->is_info();
		add_error(
			$response_ref,
			{
				message => {id => "authentication_required"},
				impact => {id => "failure"},
			},
			401
		);
		return;
	}

	# Build the user permissions response using fields already set by init_user().
	$response_ref->{result} = {id => "user_found"};
	$response_ref->{user} = {
		userid => $user_id,
		name => $User{name} // $user_id,
		moderator => ($request_ref->{moderator} ? 1 : 0),
		admin => ($request_ref->{admin} ? 1 : 0),
	};

	$log->debug("read_current_user_permissions_api - stop", {user_id => $user_id}) if $log->is_debug();

	return;
}

=head2 current_user_api ($request_ref)

Dispatch API V3 requests for the current authenticated user.

=cut

sub current_user_api ($request_ref) {

	my $sub_action = $request_ref->{current_user_sub_action} // '';
	my $method = $request_ref->{api_method};

	if (    ($sub_action eq "communication-preferences")
		and (($method eq "GET") or ($method eq "PATCH")))
	{
		_communication_preferences_api($request_ref);
	}
	elsif ($method eq "GET") {
		# Preserve the existing permissions handler and its sub-action validation.
		read_current_user_permissions_api($request_ref);
	}
	else {
		add_error(
			$request_ref->{api_response},
			{
				message => {id => "invalid_api_method"},
				field => {
					id => "api_method",
					value => $method,
					api_action => $request_ref->{api_action},
				},
				impact => {id => "failure"},
			},
			405
		);
	}

	return;
}

# Add an error to a communication preferences API response.
sub _communication_preferences_api_error ($request_ref, $id, $status_code, $field = undef) {

	my $error_ref = {
		message => {id => $id},
		impact => {id => "failure"},
	};

	if (defined $field) {
		$error_ref->{field} = {id => $field};
	}

	add_error($request_ref->{api_response}, $error_ref, $status_code);

	return;
}

=head2 _communication_preferences_api ($request_ref)

Read or update the authenticated user's communication preferences.

=cut

sub _communication_preferences_api ($request_ref) {

	set_http_response_header($request_ref, "Cache-Control", "no-store");

	# Require the exact communication preferences endpoint.
	if (   (($request_ref->{api_version} // 0) < 3)
		or (scalar @{$request_ref->{components} // []} != 4))
	{
		_communication_preferences_api_error($request_ref, "invalid_api_action", 404);
		return;
	}

	my $user_id = $request_ref->{user_id};

	if ((not defined $user_id) or ($user_id eq "")) {
		_communication_preferences_api_error($request_ref, "authentication_required", 401);
		return;
	}

	# For session-authenticated browser requests, require the same origin
	# when the browser supplies an Origin header.
	my $origin = get_http_request_header("Origin");

	if (    defined $origin
		and (not $request_ref->{oidc_user_id})
		and ($origin ne ($request_ref->{formatted_subdomain} // "")))
	{
		_communication_preferences_api_error($request_ref, "communication_preferences_invalid_origin", 403);
		return;
	}

	my $method = $request_ref->{api_method};

	if ($method eq "PATCH") {

		my $content_type = get_http_request_header("Content-Type") // "";

		if ($content_type !~ /\Aapplication\/json(?:\s*;|\s*\z)/i) {
			_communication_preferences_api_error($request_ref, "communication_preferences_json_required", 415);
			return;
		}

		if (ref($request_ref->{body_json}) ne "HASH") {
			_communication_preferences_api_error($request_ref, "invalid_type_must_be_object", 400, "body");
			return;
		}
	}

	if (get_oidc_implementation_level() < 2) {
		_communication_preferences_api_error($request_ref, "communication_preferences_unavailable", 503);
		return;
	}

	# Retrieve the current email and its verification status from Keycloak.
	my $keycloak_user_ref = eval {
		my $keycloak = ProductOpener::Keycloak->new();
		$keycloak->find_keycloak_user_by_username($user_id);
	};

	if ($@) {
		_communication_preferences_api_error($request_ref, "communication_preferences_unavailable", 503);
		return;
	}

	if (   (ref($keycloak_user_ref) ne "HASH")
		or (($keycloak_user_ref->{username} // "") ne $user_id)
		or (not defined $keycloak_user_ref->{email})
		or ref($keycloak_user_ref->{email})
		or ($keycloak_user_ref->{email} eq "")
		or (not is_bool($keycloak_user_ref->{emailVerified}))
		or (not $keycloak_user_ref->{emailVerified})
		or (not is_bool($keycloak_user_ref->{enabled}))
		or (not $keycloak_user_ref->{enabled}))
	{
		_communication_preferences_api_error($request_ref, "communication_preferences_verified_email_required", 403);
		return;
	}

	my $email = $keycloak_user_ref->{email};
	my $result_ref;

	if ($method eq "GET") {
		$result_ref = get_communication_preferences($email);
	}
	else {
		$result_ref = update_communication_preferences($email, $request_ref->{body_json});
	}

	my $status = $result_ref->{status};
	my $response_ref = $request_ref->{api_response};

	if ($status eq "ok") {

		$response_ref->{preferences} = $result_ref->{preferences};

		$response_ref->{result} = {
			id => $method eq "GET"
			? "communication_preferences_found"
			: "communication_preferences_updated"
		};
	}
	elsif ($status eq "invalid_patch") {
		_communication_preferences_api_error($request_ref, "communication_preferences_" . $result_ref->{error}{id},
			400, $result_ref->{error}{field});
	}
	elsif ($status eq "subscription_blocked") {
		_communication_preferences_api_error($request_ref, "communication_preferences_subscription_blocked",
			409, "topics");
	}
	elsif (($status eq "not_configured")
		or ($status eq "invalid_topic_configuration")
		or ($status eq "unavailable")
		or ($status eq "rate_limited"))
	{
		_communication_preferences_api_error($request_ref, "communication_preferences_unavailable", 503);
	}
	elsif ($status eq "update_not_confirmed") {
		_communication_preferences_api_error($request_ref, "communication_preferences_update_not_confirmed", 503);
	}
	else {
		_communication_preferences_api_error($request_ref, "communication_preferences_provider_error", 502);
	}

	return;
}

1;
