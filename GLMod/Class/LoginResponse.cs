using System;
using System.Text;
using GLMod.Constants;
using GLMod.GLEntities;

namespace GLMod.Class
{
    /// <summary>
    /// Pure helpers of the Good Loss login (/user/login): Steam ticket encoding,
    /// reading the answers of the Steam ticket and legacy logins. No IO, no logging.
    /// </summary>
    public static class LoginResponse
    {
        private const string BANNED_PREFIX = "Banned: ";

        /// <summary>
        /// Upper-case hex of the first length bytes of a Steam ticket buffer, or null when length is out of range.
        /// </summary>
        public static string ToHex(byte[] buffer, uint length)
        {
            if (buffer == null || length == 0 || length > buffer.Length)
            {
                return null;
            }

            var hex = new StringBuilder((int)length * 2);
            for (int i = 0; i < length; i++)
            {
                hex.Append(buffer[i].ToString("X2"));
            }
            return hex.ToString();
        }

        /// <summary>
        /// Reads the JSON answer of a Steam ticket login; false unless it holds a game token and an account name.
        /// </summary>
        public static bool TryParseTicketLogin(string body, out GLLoginResponse login)
        {
            if (!PlayerApiResponse.TryParse(body, out login)
                || string.IsNullOrEmpty(login.token)
                || !login.token.StartsWith(GameConstants.GAME_TOKEN_PREFIX, StringComparison.Ordinal)
                || string.IsNullOrEmpty(login.username))
            {
                login = null;
                return false;
            }
            return true;
        }

        /// <summary>
        /// Ban reason of a 403 "Banned: reason" answer, or null when the body is not a ban.
        /// </summary>
        public static string ReadBanReason(string body)
        {
            string trimmed = body?.Trim('"').Trim();
            if (string.IsNullOrEmpty(trimmed) || !trimmed.StartsWith(BANNED_PREFIX, StringComparison.OrdinalIgnoreCase))
            {
                return null;
            }
            return trimmed.Substring(BANNED_PREFIX.Length);
        }

        /// <summary>
        /// Log detail of a failed /user/login answer. Never holds the body of a 2xx answer
        /// or of a body with a game token: an answer refused by TryParseTicketLogin may still carry one.
        /// </summary>
        public static string FailureDetail(int statusCode, string body)
        {
            bool success = statusCode >= 200 && statusCode < 300;
            if (success || (body != null && body.Contains(GameConstants.GAME_TOKEN_PREFIX, StringComparison.Ordinal)))
            {
                return $"HTTP {statusCode} unexpected answer (body hidden: it may hold the game token)";
            }
            return $"HTTP {statusCode} {PlayerApiResponse.ReadError(body) ?? PlayerApiResponse.Snippet(body, 100)}";
        }

        /// <summary>
        /// Account name of a legacy token ("username#keycloakId"), or "" when it has none.
        /// </summary>
        public static string AccountNameOfLegacyToken(string token)
        {
            if (string.IsNullOrEmpty(token))
            {
                return "";
            }
            int hashIndex = token.IndexOf('#');
            return hashIndex > 0 ? token.Substring(0, hashIndex) : "";
        }

        /// <summary>
        /// Whether a game token expiring at expiresAt (Unix s) can still be reused at nowSeconds.
        /// </summary>
        public static bool CanReuseToken(long? expiresAt, long nowSeconds)
        {
            return expiresAt.HasValue && expiresAt.Value - nowSeconds >= GameConstants.GAME_TOKEN_REUSE_MARGIN_SECONDS;
        }

        /// <summary>
        /// Whether an account name is a temporary account of the site ("Player_..."), still to activate.
        /// </summary>
        public static bool IsTemporaryAccount(string accountName)
        {
            return accountName != null && accountName.StartsWith(GameConstants.TEMPORARY_ACCOUNT_PREFIX, StringComparison.Ordinal);
        }
    }
}
