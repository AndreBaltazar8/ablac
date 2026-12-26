# @@ repository:block SHA-256 (first 16 digits) run|build|object
# The script puts README imports first. @body inserts the remaining lines,
# @invoice the input data from the signed invoice example. No shell evaluation.
@@ abla-blockchain:1 7461786f45fea42b build
@body
@@ abla-blockchain:2 53a54232e647cf5f run
@body
fun main: int = if (evmIsHex("ff") && keccak256("").size == 32) 0 else 1
@@ abla-cli:1 e96057fe25b247f9 run
fun main: int {
@body
if (match.succeeded) 0 else 1
}
@@ abla-mcp:1 acad8e3a2cce6d16 run
@body
fun main { val _server = mcpServer("test","1","demo") }
@@ abla-mcp:2 aed0e89c9198864b run
@body
fun main { val _server = mcpServer("test","1","demo") }
@@ abla-mcp:3 d36f6d573c33d458 run
@body
@@ abla-mcp:4 e7421bfb4b3276e5 run
import github("AndreBaltazar8/abla-mcp")
import "abla/sys/linux/net"
fun example(server: McpServer, other: McpStdio): void {
@body
}
fun main {
 val server = mcpServer("echo", "1", "demo")
 example(server, mcpStdio(server, 1))
}
@@ abla-mjml:1 8f9cc0845e3d3daf run
@body
fun main: int = if (html.size > 0 && text.size > 0) 0 else 1
@@ abla-mobile:1 b13c35dc0a42af01 object
@body
@@ abla-mvc:1 b8aec4284062a3a8 run
import "abla/io"
fun incrementCounter(n: int): MvcAction = replace("#counter", mvcHtmlText("$n"))
@body
fun main { println(page(1).render()) }
@@ abla-mvc:10 775c59578d7cce56 run
import github("AndreBaltazar8/abla-mvc")
import "abla/io"
@body
fun main { println(avatar("pic").render()) }
@@ abla-mvc:2 e1370fd4ee24f862 run
import github("AndreBaltazar8/abla-mvc")
import "abla/io"
fun incrementCounter(n: int): MvcAction = replace("#counter", mvcHtmlText("$n"))
class CounterModel(val counter: int)
@client
fun incrementLocally(n: int): int = n+1
@body
fun main { println(counterView(CounterModel(2)).render()) }
@@ abla-mvc:3 0f533f95220230c7 run
@body
@@ abla-mvc:4 e4760dcd4a492b72 run
import github("AndreBaltazar8/abla-mvc")
@client
fun incrementLocally(n: int): int = n+1
@body
fun main: int = 0
@@ abla-mvc:5 5f60b7efb80ccf9b run
import github("AndreBaltazar8/abla-mvc")
import "abla/io"
@body
fun main { println(controls(3).render()) }
@@ abla-mvc:6 dd7bcabb0971b3c0 run
import github("AndreBaltazar8/abla-mvc")
import "abla/io"
@body
fun main { println(presence().render()) }
@@ abla-mvc:7 d8d931941f679085 run
import github("AndreBaltazar8/abla-mvc")
import "abla/http"
fun main {
val application = httpRouter()
@body
}
@@ abla-mvc:8 ec85f87d5fd504bc run
import github("AndreBaltazar8/abla-mvc")
import "abla/io"
@body
fun main { println(field().render()) }
@@ abla-mvc:9 3c05f7244be1cbc6 run
import github("AndreBaltazar8/abla-mvc")
import "abla/io"
@body
fun main { println(card("A").render()) }
@@ abla-nats:1 79eeba227ec171d7 run
@body
fun main { val _cfg = natsConfigFromEnvironment() }
@@ abla-nats:2 2eddeee081a4636c run
@body
fun main { val _cfg = natsConfigFromEnvironment() }
@@ abla-nats:3 dbcbd8f4f47820b9 build
@body
@@ abla-nats:4 29d8d499deab553c build
import "../../abla-nats/src/nats.ab"
fun handleOrder(message: NatsMessage) {}
fun logEvent(kind: string, detail: string) {}
@body
@@ abla-nats:5 efaafb8bd1936a75 build
import github("AndreBaltazar8/abla-nats")
fun example(var nats: NatsClient, payload: string): void {
@body
}
fun main: int = 0
@@ abla-pdf:1 e7c9aa66d39c2247 run
@body
@@ abla-postgres:1 a1b1bfe63e3aed00 run
@body
fun main { val _cfg = pgConfigFromEnvironment() }
@@ abla-postgres:2 52f0337152228140 run
@body
fun main { val _cfg = pgConfigFromEnvironment() }
@@ abla-postgres:3 dbaefb715a4bc9b3 build
@body
@@ abla-postgres:4 dbf6ee2684cd75d5 build
import github("AndreBaltazar8/abla-postgres")
fun example(config: PgConfig): void {
@body
}
fun main: int = 0
@@ abla-postgres:5 1dae3d97764dcd69 build
import github("AndreBaltazar8/abla-postgres")
fun example(var client: PgClient, org: string): void {
@body
}
fun main: int = 0
@@ abla-postgres:6 3d4440e53e72fcd3 build
import github("AndreBaltazar8/abla-postgres")
fun example(): void {
@body
}
fun main: int = 0
@@ abla-postgres:7 7b39923c6fb9f566 build
import "../../abla-postgres/src/postgres.ab"
fun example(var client: PgClient, id: string): void {
@body
}
fun main: int = 0
@@ abla-printers:1 031887a0f82a4b19 run
@body
@@ abla-printers:2 0edf6ff9f56d2bab run
@body
fun main: int = 0
@@ abla-qr:1 e9b86e0c0cb1ed98 run
@body
fun main: int = if (writeTicket("ticket") && readTicket(path("ticket.png").readText()) == "ticket") 0 else 1
@@ abla-redis:1 55615cf5e557bbcd run
@body
fun main { val _cfg = redisConfigFromEnvironment() }
@@ abla-redis:2 05b5cb1cf2c39f6b run
@body
fun main { val _cfg = redisConfigFromEnvironment() }
@@ abla-redis:3 dd14379c1fea0c7a build
@body
@@ abla-redis:4 a2b99fff8b4bea4c build
@body
@@ abla-s3:1 9e8ddaed9aa29fee build
@body
fun main: int = 0
@@ abla-s3:2 65fe877ba946bc99 build
import "abla/io"
import github("AndreBaltazar8/abla-s3")
fun example(var client: S3Client): void {
@body
}
fun main: int = 0
@@ abla-s3:3 f5d051c1824e873c build
fun example(): void {
@body
}
fun main: int = 0
@@ abla-saft:1 583db9949714ea8a run
@body
fun main: int {
    val signer = saftRsaSignerFromPem(path("key.pem").readText(), 1).signer ?? return 1
@invoice
    val file = SaftFile(header, master, salesInvoices = saftSalesInvoices([invoice]))
    if (issue(file, invoice, signer, "")) 0 else 1
}
@@ abla-saft:2 209bfb200e191b17 run
import github("AndreBaltazar8/abla-saft")
import "abla/fs"
fun nextPage(): array<SaftInvoice> = []
fun example(header: SaftHeader, masterFiles: SaftMasterFiles, numberOfEntries: int, totalDebit: SaftDecimal, totalCredit: SaftDecimal): void {
@body
}
fun main {
@invoice
    example(header, master, 0, dec("0"), dec("0"))
}
@@ abla-saft:3 dd2eaaf5741d6f6d run
import github("AndreBaltazar8/abla-saft")
import "abla/fs"
fun use(h: SaftHeader?, m: SaftMasterFiles?) {}
fun store(d: SaftInvoice?) {}
fun example(key: SaftRsaPublicKey?): void {
@body
}
fun main { example(null) }
@@ abla-saft:4 697f3a14e97161a6 run
import github("AndreBaltazar8/abla-saft")
import "abla/fs"
fun example(var invoice: SaftInvoice, previousHash: string): void {
@body
}
fun main: int {
@invoice
    example(invoice, "")
    if (invoice.hash == "") 1 else 0
}
@@ abla-saft:5 c3cf65f44808481d build
import github("AndreBaltazar8/abla-saft/xsd")
import "abla/io"
import "abla/fs"
fun example(): void {
@body
}
fun main { example() }
@@ abla-smtp:1 9a6757357aaebdc9 build
fun example(config: SmtpConfig, message: SmtpMessage): void {
@body
}
fun main: int = 0
@@ abla-smtp:2 4c281e1f3b903d39 build
import github("AndreBaltazar8/abla-smtp")
fun example(config: ImapConfig, message: SmtpMessage, uid: string, fetched: ImapMessage): void {
@body
}
fun main: int = 0
@@ abla-soap:1 16efdde390598d05 build
val password = ""
val pfxPassword = ""
@body
@@ abla-soap:2 03beff64187519bd run
@body
val src = #shopClient()
fun main: int = if (src.size > 0) 0 else 1
@@ abla-soap:3 7df7f4a887a7b126 run
fun main {
    val responseBytes = "<test/>"
@body
}
@@ abla-soap:4 028df27a9ea90ef2 run
import github("AndreBaltazar8/abla-soap")
import "abla/http"
fun main: int {
    val reply = "<e:Envelope xmlns:e=\"http://schemas.xmlsoap.org/soap/envelope/\"><e:Body><pong/></e:Body></e:Envelope>"
    val wire = "HTTP/1.1 200 OK\r\nContent-Type: text/xml\r\nContent-Length: ${reply.size}\r\n\r\n$reply"
    val client = soapClient(httpClient("h", { request: string, maximum: int, timeout: int -> HttpTransportResult(wire, true) }), "/")
@body
    if (response.ok()) 0 else 1
}
@@ abla-testrunner:1 0bbd15a9c245fe96 run
@body
@@ abla-web:1 b0b01d4d8614c937 build
@body
@@ abla-web:2 74cbec3b5501010d run
import github("AndreBaltazar8/abla-web/basic")
import "abla/http"
import "abla/json"
@body
fun main: int {
    val user = authenticate("sample").user
    val response = profile(WebContext(httpGet("/"), null).withJsonLocal("user", user))
    if (response.status == 200) 0 else 1
}
@@ abla-web:3 9d691be0f14ef44f build
@body
@@ abla-xml:1 6113682cd16cb7fa run
@body
@@ abla-xml:2 2c162f6a3cd6f93c run
import github("AndreBaltazar8/abla-xml")
import "abla/fs"
fun main {
val rows = ["a","b"]
@body
}
@@ abla-xml:3 4be0c1116fb29927 run
import github("AndreBaltazar8/abla-xml")
import "abla/fs"
fun main {
@body
}
@@ abla-xml:4 646f1012b0f01d49 run
@body
