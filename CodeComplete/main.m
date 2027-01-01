// Runs inside macOS. Answers completion requests read from standard input with the Swift compiler's
// sourcekitd, loaded into this process: its usual background service doesn't answer in the container.
#import <Foundation/Foundation.h>
#import <dlfcn.h>

typedef void *uid_t_;
typedef void *object_t;
typedef void *response_t;
typedef struct { uint64_t data[3]; } variant_t;

static void (*initialize)(void);
static uid_t_ (*uid)(const char *);
static object_t (*dictionary)(const void *, const void *, size_t);
static void (*setString)(object_t, uid_t_, const char *);
static void (*setInt)(object_t, uid_t_, int64_t);
static void (*setUID)(object_t, uid_t_, uid_t_);
static void (*setValue)(object_t, uid_t_, object_t);
static object_t (*array)(const object_t *, size_t);
static void (*appendString)(object_t, size_t, const char *);
static response_t (*send_sync)(object_t);
static bool (*isError)(response_t);
static const char *(*errorText)(response_t);
static variant_t (*value)(response_t);
static variant_t (*member)(variant_t, uid_t_);
static bool (*boolean)(variant_t, uid_t_);
static const char *(*string)(variant_t, uid_t_);
static int64_t (*integer)(variant_t, uid_t_);
static uid_t_ (*kindOf)(variant_t, uid_t_);
static const char *(*uidText)(uid_t_);
static size_t (*count)(variant_t);
static int (*typeOf)(variant_t);
static variant_t (*element)(variant_t, size_t);
static void (*dispose)(response_t);
static void (*release_)(object_t);

static void load(const char *path) {
    void *library = dlopen(path, RTLD_NOW);
    if (!library) { fprintf(stderr, "%s\n", dlerror()); exit(1); }
#define LOAD(pointer, name) *(void **)&pointer = dlsym(library, "sourcekitd_" name); if (!pointer) exit(2);
    LOAD(initialize, "initialize") LOAD(uid, "uid_get_from_cstr") LOAD(dictionary, "request_dictionary_create")
    LOAD(setString, "request_dictionary_set_string") LOAD(setInt, "request_dictionary_set_int64")
    LOAD(setUID, "request_dictionary_set_uid") LOAD(setValue, "request_dictionary_set_value")
    LOAD(array, "request_array_create") LOAD(appendString, "request_array_set_string")
    LOAD(send_sync, "send_request_sync") LOAD(isError, "response_is_error")
    LOAD(errorText, "response_error_get_description") LOAD(value, "response_get_value")
    LOAD(member, "variant_dictionary_get_value") LOAD(integer, "variant_dictionary_get_int64") LOAD(boolean, "variant_dictionary_get_bool") LOAD(string, "variant_dictionary_get_string")
    LOAD(kindOf, "variant_dictionary_get_uid") LOAD(uidText, "uid_get_string_ptr")
    LOAD(count, "variant_array_get_count") LOAD(typeOf, "variant_get_type") LOAD(element, "variant_array_get_value")
    LOAD(dispose, "response_dispose") LOAD(release_, "request_release")
}

/// Takes out the "<#...#>" markers, and says where the first one was.
static NSString *plain(NSString *text, NSInteger *cursor) {
    NSMutableString *result = [text mutableCopy];
    *cursor = -1;
    NSRange start;
    while ((start = [result rangeOfString:@"<#"]).location != NSNotFound) {
        NSRange end = [result rangeOfString:@"#>" options:0 range:NSMakeRange(start.location, result.length - start.location)];
        if (end.location == NSNotFound) break;
        if (*cursor < 0) *cursor = start.location;
        [result deleteCharactersInRange:NSMakeRange(start.location, NSMaxRange(end) - start.location)];
    }
    return result;
}

static NSArray *complete(NSDictionary *request, NSString **failure) {
    object_t message = dictionary(NULL, NULL, 0);
    setUID(message, uid("key.request"), uid("source.request.codecomplete"));
    setString(message, uid("key.sourcefile"), [request[@"file"] fileSystemRepresentation]);
    setString(message, uid("key.sourcetext"), [request[@"text"] UTF8String]);
    setInt(message, uid("key.offset"), [request[@"offset"] longLongValue]);
    object_t arguments = array(NULL, 0);
    for (NSString *argument in request[@"arguments"]) appendString(arguments, (size_t)-1, argument.UTF8String);
    setValue(message, uid("key.compilerargs"), arguments);

    response_t response = send_sync(message);
    release_(arguments);
    release_(message);
    if (isError(response)) {
        *failure = @(errorText(response));
        dispose(response);
        return @[];
    }

    NSString *prefix = request[@"prefix"];
    variant_t results = member(value(response), uid("key.results"));
    NSArray *contexts = @[@"local", @"thisclass", @"superclass", @"otherclass", @"thismodule", @"exprspecific"];
    NSMutableArray *items = [NSMutableArray array];
    for (size_t index = 0, total = count(results); index < total; index++) {
        variant_t result = element(results, index);
        const char *nameText = string(result, uid("key.name"));
        if (!nameText) continue;
        NSString *name = @(nameText);
        BOOL starts = prefix.length == 0 || [name hasPrefix:prefix];
        if (!starts && [name rangeOfString:prefix options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
        const char *source = string(result, uid("key.sourcetext"));
        const char *type = string(result, uid("key.typename"));
        uid_t_ context = kindOf(result, uid("key.context"));
        NSString *contextName = context ? [@(uidText(context)) componentsSeparatedByString:@"."].lastObject : @"";
        NSUInteger rank = [contexts indexOfObject:contextName];
        NSInteger cursor;
        NSString *insert = plain(source ? @(source) : name, &cursor);
        [items addObject:@{
            @"label": name, @"insert": insert, @"cursor": @(cursor), @"detail": type ? @(type) : @"",
            @"order": @[@(starts ? 0 : 1), @(boolean(result, uid("key.not_recommended")) ? 1 : 0), @(rank == NSNotFound ? contexts.count : rank), @([name hasPrefix:@"_"] ? 1 : 0)],
        }];
    }
    dispose(response);
    [items sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        for (int i = 0; i < 4; i++) {
            NSComparisonResult order = [a[@"order"][i] compare:b[@"order"][i]];
            if (order != NSOrderedSame) return order;
        }
        return [a[@"label"] localizedStandardCompare:b[@"label"]];
    }];
    return [items subarrayWithRange:NSMakeRange(0, MIN(items.count, 40))];
}

/// The entries of a list that may not be there.
static size_t length(variant_t list) { return typeOf(list) == 2 ? count(list) : 0; }

/// Adds a diagnostic's own edits, if it has any, as one choice.
static void addFix(NSMutableArray *fixes, variant_t diagnostic, const char *title) {
    variant_t fixits = member(diagnostic, uid("key.fixits"));
    NSMutableArray *edits = [NSMutableArray array];
    for (size_t index = 0, total = length(fixits); index < total; index++) {
        variant_t fixit = element(fixits, index);
        const char *text = string(fixit, uid("key.sourcetext"));
        [edits addObject:@{@"offset": @(integer(fixit, uid("key.offset"))), @"length": @(integer(fixit, uid("key.length"))),
                           @"text": text ? @(text) : @""}];
    }
    if (edits.count && title) [fixes addObject:@{@"title": @(title), @"edits": edits}];
}

/// The compiler's errors and warnings for a file as it is on disk.
static NSArray *diagnose(NSDictionary *request, NSString **failure) {
    object_t message = dictionary(NULL, NULL, 0);
    setUID(message, uid("key.request"), uid("source.request.diagnostics"));
    setString(message, uid("key.sourcefile"), [request[@"file"] fileSystemRepresentation]);
    object_t arguments = array(NULL, 0);
    for (NSString *argument in request[@"arguments"]) appendString(arguments, (size_t)-1, argument.UTF8String);
    setValue(message, uid("key.compilerargs"), arguments);

    response_t response = send_sync(message);
    release_(arguments);
    release_(message);
    if (isError(response)) {
        *failure = @(errorText(response));
        dispose(response);
        return @[];
    }
    variant_t list = member(value(response), uid("key.diagnostics"));
    NSMutableArray *found = [NSMutableArray array];
    for (size_t index = 0, total = count(list); index < total; index++) {
        variant_t diagnostic = element(list, index);
        uid_t_ severity = kindOf(diagnostic, uid("key.severity"));
        const char *text = string(diagnostic, uid("key.description"));
        const char *path = string(diagnostic, uid("key.filepath"));
        NSString *level = severity ? [@(uidText(severity)) componentsSeparatedByString:@"."].lastObject : @"";
        if (!text || [level isEqualToString:@"note"]) continue;
        NSMutableArray *fixes = [NSMutableArray array];
        addFix(fixes, diagnostic, text);
        // Most suggestions hang off the notes under a problem.
        variant_t notes = member(diagnostic, uid("key.diagnostics"));
        for (size_t note = 0, noted = length(notes); note < noted; note++) {
            variant_t child = element(notes, note);
            addFix(fixes, child, string(child, uid("key.description")));
        }
        [found addObject:@{
            @"fixes": fixes,
            @"error": @([level isEqualToString:@"error"]), @"message": @(text), @"file": path ? @(path) : request[@"file"],
            @"line": @(integer(diagnostic, uid("key.line"))), @"column": @(integer(diagnostic, uid("key.column"))),
        }];
    }
    dispose(response);
    return found;
}

/// Where the name at a position is declared.
static NSDictionary *define(NSDictionary *request, NSString **failure) {
    object_t message = dictionary(NULL, NULL, 0);
    setUID(message, uid("key.request"), uid("source.request.cursorinfo"));
    setString(message, uid("key.sourcefile"), [request[@"file"] fileSystemRepresentation]);
    setString(message, uid("key.sourcetext"), [request[@"text"] UTF8String]);
    setInt(message, uid("key.offset"), [request[@"offset"] longLongValue]);
    object_t arguments = array(NULL, 0);
    for (NSString *argument in request[@"arguments"]) appendString(arguments, (size_t)-1, argument.UTF8String);
    setValue(message, uid("key.compilerargs"), arguments);

    response_t response = send_sync(message);
    release_(arguments);
    release_(message);
    if (isError(response)) {
        *failure = @(errorText(response));
        dispose(response);
        return @{};
    }
    variant_t info = value(response);
    const char *path = string(info, uid("key.filepath"));
    const char *module = string(info, uid("key.modulename"));
    NSDictionary *found = @{@"file": path ? @(path) : @"", @"module": module ? @(module) : @"",
                            @"offset": @(integer(info, uid("key.offset")))};
    dispose(response);
    return found;
}

/// Each message is a line with its length, then that many bytes of JSON.
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) return 64;
        load(argv[1]);
        initialize();
        char line[32];
        while (fgets(line, sizeof line, stdin)) {
            @autoreleasepool {
                size_t length = strtoul(line, NULL, 10);
                NSMutableData *body = [NSMutableData dataWithLength:length];
                if (fread(body.mutableBytes, 1, length, stdin) != length) break;
                NSDictionary *request = [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
                if (!request) continue;
                NSString *failure = nil;
                BOOL checks = [request[@"kind"] isEqual:@"diagnose"];
                BOOL defines = [request[@"kind"] isEqual:@"definition"];
                id answer = defines ? define(request, &failure) : checks ? diagnose(request, &failure) : complete(request, &failure);
                NSDictionary *reply = @{@"id": request[@"id"], defines ? @"definition" : checks ? @"diagnostics" : @"items": answer,
                                        @"error": failure ?: @""};
                NSData *data = [NSJSONSerialization dataWithJSONObject:reply options:0 error:NULL];
                printf("%zu\n", (size_t)data.length);
                fwrite(data.bytes, 1, data.length, stdout);
                fflush(stdout);
            }
        }
    }
    return 0;
}
