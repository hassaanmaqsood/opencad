#!/usr/bin/env node
/**
 * @file mcp.ts
 * Zero-dependency OpenCAD stdio Model Context Protocol (MCP) server
 * designed for 1B–3B+ local & cloud LLMs with strict <120-token responses.
 */
export declare const MCP_TEMPLATES: Record<string, string>;
export declare const MCP_TOOLS: ({
    name: string;
    description: string;
    inputSchema: {
        type: string;
        properties: {
            name: {
                type: string;
                enum: string[];
            };
            source?: undefined;
            vars?: undefined;
            autofix?: undefined;
            var_id?: undefined;
            value?: undefined;
            format?: undefined;
            path?: undefined;
            view?: undefined;
            plane?: undefined;
            offset?: undefined;
            width?: undefined;
            height?: undefined;
        };
        required?: undefined;
    };
} | {
    name: string;
    description: string;
    inputSchema: {
        type: string;
        required: string[];
        properties: {
            source: {
                type: string;
            };
            vars: {
                type: string;
            };
            autofix: {
                type: string;
            };
            name?: undefined;
            var_id?: undefined;
            value?: undefined;
            format?: undefined;
            path?: undefined;
            view?: undefined;
            plane?: undefined;
            offset?: undefined;
            width?: undefined;
            height?: undefined;
        };
    };
} | {
    name: string;
    description: string;
    inputSchema: {
        type: string;
        properties: {
            var_id: {
                type: string;
            };
            value: {
                type: string;
            };
            vars: {
                type: string;
            };
            name?: undefined;
            source?: undefined;
            autofix?: undefined;
            format?: undefined;
            path?: undefined;
            view?: undefined;
            plane?: undefined;
            offset?: undefined;
            width?: undefined;
            height?: undefined;
        };
        required?: undefined;
    };
} | {
    name: string;
    description: string;
    inputSchema: {
        type: string;
        required: string[];
        properties: {
            format: {
                type: string;
                enum: string[];
            };
            path: {
                type: string;
            };
            view: {
                type: string;
                enum: string[];
            };
            plane: {
                type: string;
                enum: string[];
            };
            offset: {
                type: string;
            };
            width: {
                type: string;
            };
            height: {
                type: string;
            };
            name?: undefined;
            source?: undefined;
            vars?: undefined;
            autofix?: undefined;
            var_id?: undefined;
            value?: undefined;
        };
    };
})[];
export declare class OpenCadMcpSession {
    private cad;
    private model;
    private ensureCad;
    callTool(name: string, args?: Record<string, any>): Promise<{
        text: string;
        isError?: boolean;
    }>;
    dispose(): void;
}
export declare function startStdioMcpServer(): Promise<void>;
//# sourceMappingURL=mcp.d.ts.map