"""Authentication is delegated to Supabase Auth get_user(token), which validates the access token.
Authorization is then checked against the server-side Pilot operator registry.
The service-role key is read only from the server environment and is never returned to clients.
"""
