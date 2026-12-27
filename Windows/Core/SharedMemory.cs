using System.Text.RegularExpressions;

namespace Kestrel;

static partial class SharedMemory
{
    public const string Unpaired = "Pair with your Mac bridge in Settings to use shared memory.";
    public const string Unavailable = "I couldn’t confirm that shared memory request. Check that the Mac bridge is running with shared memory enabled.";

    [GeneratedRegex(@"^(remember that\b|my name is\b|(?:today|yesterday) i\b|what(?: is|'s|’s|s) my name[.!?]*$|what did i do (?:today|yesterday|two days ago|on \d{4}-\d{2}-\d{2})[.!?]*$|what do you remember(?: about\b|[.!?]*$)|forget (?:my name|all my shared memories)[.!?]*$)", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex Request();

    public static bool Matches(string words) => Request().IsMatch(words.Trim());
}
