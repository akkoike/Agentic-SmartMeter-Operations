using System;
using System.Collections.Generic;
using System.IO;
using System.Xml.Linq;
using Newtonsoft.Json.Linq;

// Minimal stand-in for the API Management "context" used by the set-body expressions.
public sealed class PolicyBody
{
    private readonly string _xml;
    public PolicyBody(string xml) { _xml = xml; }
    public T As<T>(bool preserveContent = false) where T : class
    {
        if (typeof(T) == typeof(XDocument)) { return XDocument.Parse(_xml) as T; }
        throw new NotSupportedException(typeof(T).Name);
    }
}

public sealed class PolicyRequest
{
    public PolicyRequest(string xml) { Body = new PolicyBody(xml); }
    public PolicyBody Body { get; }
}

public sealed class PolicyContext
{
    // The API-level policy (ingest-api.xml) sets "requestId" from X-Request-Id before the operation policies run.
    public const string TestRequestId = "00000000-0000-4000-8000-000000000001";
    public PolicyContext(string xml)
    {
        Request = new PolicyRequest(xml);
        Variables = new Dictionary<string, object> { ["requestId"] = TestRequestId };
    }
    public PolicyRequest Request { get; }
    public IReadOnlyDictionary<string, object> Variables { get; }
}

public static class Program
{
    // Arguments: pairs of <policy name> <request XML path>. Prints one JSON line per pair.
    public static int Main(string[] args)
    {
        var transforms = Transforms.All();
        for (var i = 0; i + 1 < args.Length; i += 2)
        {
            var name = args[i];
            var output = new JObject { ["name"] = name };
            try
            {
                var context = new PolicyContext(File.ReadAllText(args[i + 1]));
                output["output"] = transforms[name](context);
            }
            catch (Exception ex)
            {
                output["error"] = ex.GetType().Name + ": " + ex.Message;
            }
            Console.WriteLine(output.ToString(Newtonsoft.Json.Formatting.None));
        }
        return 0;
    }
}
