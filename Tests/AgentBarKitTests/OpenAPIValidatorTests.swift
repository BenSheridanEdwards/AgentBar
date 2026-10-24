import Foundation
import Testing

struct OpenAPIValidatorTests {
    static let fixture = #"""
    paths:
      /fixture:
        get:
          responses:
            '200': { $ref: '#/components/responses/Success' }
            '304': { description: Unchanged }
    components:
      responses:
        Success:
          description: OK
          content:
            application/json:
              schema: { $ref: '#/components/schemas/Record' }
              example: { id: ab, count: 2, flag: true, choice: first }
      schemas:
        Record:
          type: object
          additionalProperties: false
          required: [id, count, flag, choice]
          properties:
            id: { type: string, pattern: '^[a-z]+$', minLength: 2, maxLength: 4 }
            count: { type: integer, minimum: 1, maximum: 3 }
            flag: { type: boolean, const: true }
            choice: { type: string, enum: [first, second] }
            child: { oneOf: [{ $ref: '#/components/schemas/Child' }, { type: 'null' }] }
            children: { type: array, items: { $ref: '#/components/schemas/Child' } }
            map:
              type: object
              propertyNames: { type: string, enum: [allowed] }
              additionalProperties: { $ref: '#/components/schemas/Child' }
        Child:
          type: object
          required: [value]
          properties:
            value: { type: number }
        Derived:
          allOf:
            - $ref: '#/components/schemas/Child'
            - type: object
              required: [extra]
              properties:
                extra: { type: boolean }
    """#

    static let invalid = [
        #"{"id":2,"count":2,"flag":true,"choice":"first"}"#,
        #"{"id":"ab","flag":true,"choice":"first"}"#,
        #"{"id":"ab","count":2,"flag":true,"choice":"first","extra":0}"#,
        #"{"id":"ab","count":2,"flag":true,"choice":"third"}"#,
        #"{"id":"A!","count":2,"flag":true,"choice":"first"}"#,
        #"{"id":"abcde","count":2,"flag":true,"choice":"first"}"#,
        #"{"id":"a","count":2,"flag":true,"choice":"first"}"#,
        #"{"id":"ab","count":4,"flag":true,"choice":"first"}"#,
        #"{"id":"ab","count":0,"flag":true,"choice":"first"}"#,
        #"{"id":"ab","count":1.5,"flag":true,"choice":"first"}"#,
        #"{"id":"ab","count":true,"flag":true,"choice":"first"}"#,
        #"{"id":"ab","count":2,"flag":1,"choice":"first"}"#,
        #"{"id":"ab","count":2,"flag":false,"choice":"first"}"#,
        #"{"id":"ab","count":2,"flag":true,"choice":"first","child":{"value":"bad"}}"#,
        #"{"id":"ab","count":2,"flag":true,"choice":"first","children":[{"value":"bad"}]}"#,
        #"{"id":"ab","count":2,"flag":true,"choice":"first","map":{"wrong":{"value":1}}}"#,
        #"{"id":"ab","count":2,"flag":true,"choice":"first","map":{"allowed":{"value":false}}}"#,
    ]

    @Test(arguments: Self.invalid)
    func `invalid wire values produce violations`(_ wire: String) throws {
        let validator = try OpenAPIValidator(index: OpenAPISchemaIndex(yaml: Self.fixture))
        let json = try JSONSerialization.jsonObject(with: Data(wire.utf8))
        #expect(try !validator.validate(json: json, schema: "Record").isEmpty)
    }

    @Test func `nullable references arrays maps and inherited properties validate`() throws {
        let validator = try OpenAPIValidator(index: OpenAPISchemaIndex(yaml: Self.fixture))
        let wire = #"{"id":"ab","count":2,"flag":true,"choice":"first","child":null,"children":[{"value":2.5}],"#
            + #""map":{"allowed":{"value":1}}}"#
        #expect(try validator.validate(
            json: JSONSerialization.jsonObject(with: Data(wire.utf8)), schema: "Record").isEmpty)
        #expect(try validator.validate(json: ["value": 2, "extra": true], schema: "Derived").isEmpty)
        #expect(try !validator.validate(json: ["value": 2, "extra": true, "unknown": 1], schema: "Derived").isEmpty)
    }

    @Test func `response lookup follows component references and distinguishes bodyless responses`() throws {
        let index = try OpenAPISchemaIndex(yaml: Self.fixture)
        let schema = try #require(try index.responseSchema(method: "GET", path: "/fixture", status: 200))
        #expect(try OpenAPIValidator(index: index).validate(json: [:], schema: schema).count == 4)
        #expect(try index.responseSchema(method: "GET", path: "/fixture", status: 304) == nil)
        for (method, path, status) in [("POST", "/fixture", 200), ("GET", "/missing", 200), ("GET", "/fixture", 500)] {
            #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
                try index.responseSchema(method: method, path: path, status: status)
            }
        }
    }

    @Test func `examples are extracted with the schema they document`() throws {
        let index = try OpenAPISchemaIndex(yaml: Self.fixture)
        let examples = try index.examples()
        #expect(examples.count == 1)
        for example in examples {
            #expect(try OpenAPIValidator(index: index).validate(json: example.value.json, schema: example.schema)
                .isEmpty)
        }
    }

    @Test func `media examples without an adjacent schema fail loudly`() throws {
        let yaml = Self.fixture.replacingOccurrences(
            of: "          schema: { $ref: '#/components/schemas/Record' }\n", with: "")
        let index = try OpenAPISchemaIndex(yaml: yaml)
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try index.examples()
        }
    }

    @Test func `named request response and property examples are all extracted`() throws {
        let yaml = #"""
        paths:
          /fixture:
            post:
              requestBody:
                content:
                  application/json:
                    schema: { $ref: '#/components/schemas/Input' }
                    examples:
                      registration:
                        value: { id: ab }
              responses:
                '200':
                  content:
                    application/json:
                      schema: { $ref: '#/components/schemas/Input' }
                      examples:
                        registered:
                          value: { id: cd }
        components:
          schemas:
            Input:
              type: object
              required: [id]
              examples: [{ id: ab }]
              properties:
                id:
                  type: string
                  pattern: '^[a-z]{2}$'
                  example: xy
                  examples: [ab, cd]
        """#
        let index = try OpenAPISchemaIndex(yaml: yaml)
        let examples = try index.examples()
        #expect(Set(examples.map(\.location)) == [
            "schemas.Input.examples[0]",
            "schemas.Input.id.example",
            "schemas.Input.id.examples[0]",
            "schemas.Input.id.examples[1]",
            "paths./fixture.post.requestBody.content.application/json.registration",
            "paths./fixture.post.responses.200.content.application/json.registered",
        ])
        for example in examples {
            #expect(try OpenAPIValidator(index: index).validate(json: example.value.json, schema: example.schema)
                .isEmpty)
        }
    }

    @Test func `explicitly closed allOf branches refuse properties declared only by another branch`() throws {
        let index = try OpenAPISchemaIndex(yaml: Self.fixture)
        let closed = OpenAPIValue.object([
            "type": .string("object"),
            "additionalProperties": .bool(false),
            "properties": .object(["first": .object(["type": .string("integer")])]),
        ])
        let extensionSchema = OpenAPIValue.object([
            "type": .string("object"),
            "properties": .object(["second": .object(["type": .string("integer")])]),
        ])
        let schema = OpenAPIValue.object(["allOf": .array([closed, extensionSchema])])
        let validator = OpenAPIValidator(index: index)
        #expect(try !validator.validate(json: ["first": 1, "second": 2], schema: schema).isEmpty)
        #expect(try validator.validate(json: ["first": 1], schema: schema).isEmpty)
    }

    @Test func `oneOf requires one matching branch while anyOf permits overlap`() throws {
        let validator = try OpenAPIValidator(index: OpenAPISchemaIndex(yaml: Self.fixture))
        let branches = OpenAPIValue.array([
            .object(["type": .string("number")]),
            .object(["type": .string("integer")]),
        ])
        #expect(try validator.validate(json: 2, schema: .object(["anyOf": branches])).isEmpty)
        #expect(try !validator.validate(json: 2, schema: .object(["oneOf": branches])).isEmpty)
        #expect(try validator.validate(json: 2.5, schema: .object(["oneOf": branches])).isEmpty)
        #expect(try !validator.validate(json: "two", schema: .object(["anyOf": branches])).isEmpty)
    }

    @Test(arguments: [
        ("boolean", "1"), ("number", "true"), ("integer", "false"), ("string", "null"),
        ("object", "[]"), ("array", "{}"), ("null", "false"),
    ])
    func `primitive types reject other JSON kinds`(_ type: String, _ wire: String) throws {
        let validator = try OpenAPIValidator(index: OpenAPISchemaIndex(yaml: Self.fixture))
        let json = try JSONSerialization.jsonObject(with: Data(wire.utf8), options: [.fragmentsAllowed])
        #expect(try !validator.validate(json: json, schema: .object(["type": .string(type)])).isEmpty)
    }

    @Test func `unconstrained object schemas accept inline config links`() throws {
        let index = try OpenAPISchemaIndex(yaml: Self.fixture)
        let schema = OpenAPIValue.object(["type": .string("object")])
        #expect(try OpenAPIValidator(index: index).validate(json: ["account": "fixture"], schema: schema).isEmpty)
    }

    @Test func `optional child schema keywords are checked even without a child value`() throws {
        let yaml = "components:\n  schemas:\n    Optional:\n      type: object\n      properties:\n"
            + "        child: { type: string, unknownKeyword: true }\n"
        let index = try OpenAPISchemaIndex(yaml: yaml)
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try OpenAPIValidator(index: index).validate(json: [:], schema: "Optional")
        }
    }

    @Test(arguments: ["|", ">"])
    func `schema description blocks do not become validation keywords`(_ style: String) throws {
        let yaml = "components:\n  schemas:\n    Described:\n      type: string\n      description: \(style)\n"
            + "        unknownKeyword: true\n        required: [decoy]\n      maxLength: 4\n"
        let validator = try OpenAPIValidator(index: OpenAPISchemaIndex(yaml: yaml))
        #expect(try validator.validate(json: "word", schema: "Described").isEmpty)
        #expect(try !validator.validate(json: "longer", schema: "Described").isEmpty)
    }

    @Test(arguments: [
        "type: &anchor string", "type: *anchor", "type: [string", "type: string\n      not: { type: integer }",
        "type: string\n      pattern: '['", "type: string\n      unknownKeyword: true",
        "$ref: '#/components/schemas/Missing'", "$ref: '#/components/schemas/Unsupported'",
        "type: object\n      properties:\n        child: { type: string, type: integer }",
    ])
    func `unsupported malformed or unresolved schema constructs fail loudly`(_ declaration: String) throws {
        let index = try OpenAPISchemaIndex(yaml: "components:\n  schemas:\n    Unsupported:\n      \(declaration)\n")
        #expect(throws: OpenAPISchemaIndex.ExtractionError.self) {
            try OpenAPIValidator(index: index).validate(json: "sample", schema: "Unsupported")
        }
    }
}
