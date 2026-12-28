import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StreamableHTTPClientTransport } from '@modelcontextprotocol/sdk/client/streamableHttp.js'
import assert from 'node:assert/strict'
import fs from 'node:fs'
const url = new URL(fs.readFileSync(0,'utf-8').trim())
assert.equal(url.hostname,'127.0.0.1')
const mcp = new Client({name:'wacli-compat',version:'1.0'})
await mcp.connect(new StreamableHTTPClientTransport(url))
const tools = (await mcp.listTools()).tools
assert.equal(tools.length,12)
const result = await mcp.callTool({name:'whatsapp_status',arguments:{}})
assert.equal(result.isError,false)
assert.deepEqual(result.structuredContent,JSON.parse(result.content[0].text))
assert.equal(result.structuredContent.send_policy,'off')
await mcp.close()
console.log('PASS official MCP SDK over Streamable HTTP')
