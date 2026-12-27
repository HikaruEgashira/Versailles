// The sound of versailles_win_native.h on Linux: PipeWire, or PulseAudio, through the library of the latter.
#define _GNU_SOURCE
#include "versailles_win_native.h"

#include <math.h>
#include <pthread.h>
#include <pulse/pulseaudio.h>
#include <pulse/simple.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>

// ------------------------------------------------------------- questions ----

// One conversation with the sound server. Nothing stays open between one and the next.
typedef struct {
    pa_mainloop *loop;
    pa_context *context;
} Server;

static void nap(int ms) { usleep((useconds_t)ms * 1000); }

uint64_t versailles_win_host_time(void) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return (uint64_t)time.tv_sec * 1000000000u + (uint64_t)time.tv_nsec;
}

static int64_t now_ms(void) { return (int64_t)(versailles_win_host_time() / 1000000); }

static void leave(Server *server) {
    if (server->context) {
        pa_context_disconnect(server->context);
        pa_context_unref(server->context);
    }
    if (server->loop) pa_mainloop_free(server->loop);
}

// A server that does not answer is as good as none.
static int turn(Server *server, int64_t deadline) {
    if (now_ms() > deadline || pa_mainloop_prepare(server->loop, 50000) < 0 || pa_mainloop_poll(server->loop) < 0) return 0;
    return pa_mainloop_dispatch(server->loop) >= 0;
}

static int enter(Server *server) {
    server->loop = pa_mainloop_new();
    server->context = server->loop ? pa_context_new(pa_mainloop_get_api(server->loop), "Versailles") : NULL;
    if (server->context && pa_context_connect(server->context, NULL, PA_CONTEXT_NOAUTOSPAWN, NULL) >= 0) {
        const int64_t deadline = now_ms() + 1000;
        while (turn(server, deadline)) {
            const pa_context_state_t state = pa_context_get_state(server->context);
            if (state == PA_CONTEXT_READY) return 1;
            if (!PA_CONTEXT_IS_GOOD(state)) break;
        }
    }
    leave(server);
    return 0;
}

static int finish(Server *server, pa_operation *operation) {
    if (!operation) return 0;
    const int64_t deadline = now_ms() + 1000;
    while (pa_operation_get_state(operation) == PA_OPERATION_RUNNING && turn(server, deadline)) {}
    const int done = pa_operation_get_state(operation) == PA_OPERATION_DONE;
    if (!done) pa_operation_cancel(operation);
    pa_operation_unref(operation);
    return done;
}

typedef struct { char source[256], sink[256]; } Defaults;

static void on_server(pa_context *context, const pa_server_info *info, void *data) {
    (void)context;
    Defaults *defaults = data;
    if (!info) return;
    if (info->default_source_name) strncpy(defaults->source, info->default_source_name, 255);
    if (info->default_sink_name) strncpy(defaults->sink, info->default_sink_name, 255);
}

typedef struct { const char *wanted; char name[256]; int kind, rate, channels, is_muted; } Microphone;

static int kind_of(const pa_source_info *info) {
    const char *bus = pa_proplist_gets(info->proplist, PA_PROP_DEVICE_BUS);
    const char *shape = pa_proplist_gets(info->proplist, PA_PROP_DEVICE_FORM_FACTOR);
    if (bus && strcmp(bus, "bluetooth") == 0) return 2;
    if (bus && strcmp(bus, "usb") == 0) return 3;
    return (shape && strcmp(shape, "internal") == 0) || (bus && strcmp(bus, "pci") == 0) ? 1 : 0;
}

static void on_source(pa_context *context, const pa_source_info *info, int end, void *data) {
    (void)context;
    Microphone *microphone = data;
    // The monitor of an output hears what the computer plays, not the person.
    if (end || !info || !info->name || info->monitor_of_sink != PA_INVALID_INDEX) return;
    if (microphone->name[0] && strcmp(info->name, microphone->wanted) != 0) return;
    strncpy(microphone->name, info->name, 255);
    microphone->kind = kind_of(info);
    microphone->rate = (int)info->sample_spec.rate;
    microphone->channels = info->sample_spec.channels;
    microphone->is_muted = info->mute;
}

// The one the person chose, or any other real one.
static int find_microphone(Server *server, Microphone *microphone) {
    Defaults defaults = {0};
    finish(server, pa_context_get_server_info(server->context, on_server, &defaults));
    *microphone = (Microphone){.wanted = defaults.source};
    finish(server, pa_context_get_source_info_list(server->context, on_source, microphone));
    microphone->wanted = NULL;
    return microphone->name[0] != 0;
}

int versailles_win_default_microphone_info(char *id, int capacity, int *kind, int *rate, int *channels, int *muted) {
    Microphone microphone;
    Server server = {0};
    if (!enter(&server)) return 0;
    const int found = find_microphone(&server, &microphone);
    leave(&server);
    if (!found) return 0;
    if (id && capacity > 0) snprintf(id, (size_t)capacity, "%s", microphone.name);
    if (kind) *kind = microphone.kind;
    if (rate) *rate = microphone.rate;
    if (channels) *channels = microphone.channels;
    if (muted) *muted = microphone.is_muted;
    return 1;
}

int versailles_win_has_microphone(void) { return versailles_win_default_microphone_info(NULL, 0, NULL, NULL, NULL, NULL); }

static int is_audible(const pa_sink_input_info *info) {
    return !info->corked && !info->mute && !(info->has_volume && pa_cvolume_is_muted(&info->volume));
}

// ------------------------------------------------------------- outputs ----

// An output at zero keeps this little, which nobody hears: at zero itself it would forget how loud each side was.
enum { NOTHING = PA_VOLUME_NORM / 256 };

typedef struct { pa_cvolume volume; int found, muted, headphones; uint32_t index; char port[256]; } Output;

static int has_word(const char *text, const char *word) { return text && strcasestr(text, word) != NULL; }

// `port`: PA_DEVICE_PORT_TYPE of the one in use, and its name. `shape`: what the device says it is. Hands-free is a kit for the car or
// for the table, which the whole room hears.
int versailles_linux_is_worn(int port, const char *name, const char *shape) {
    switch (port) {
        case PA_DEVICE_PORT_TYPE_HEADPHONES: case PA_DEVICE_PORT_TYPE_HEADSET: case PA_DEVICE_PORT_TYPE_EARPIECE: case PA_DEVICE_PORT_TYPE_HANDSET:
            return 1;
        case PA_DEVICE_PORT_TYPE_UNKNOWN: case PA_DEVICE_PORT_TYPE_BLUETOOTH: case PA_DEVICE_PORT_TYPE_USB: case PA_DEVICE_PORT_TYPE_ANALOG:
            break;
        default: return 0;
    }
    return has_word(name, "headphone") || has_word(name, "headset")
        || (shape && (!strcmp(shape, "headphone") || !strcmp(shape, "headset") || !strcmp(shape, "handset")));
}

static int is_headphones(const pa_sink_info *info) {
    const pa_sink_port_info *port = info->active_port;
    // Nothing is plugged in there.
    if (port && port->available == PA_PORT_AVAILABLE_NO) return 0;
    return versailles_linux_is_worn(port ? (int)port->type : PA_DEVICE_PORT_TYPE_UNKNOWN, port ? port->name : NULL,
                                    pa_proplist_gets(info->proplist, PA_PROP_DEVICE_FORM_FACTOR));
}

static void on_sink(pa_context *context, const pa_sink_info *info, int end, void *data) {
    (void)context;
    Output *output = data;
    if (end || !info) return;
    output->volume = info->volume;
    output->muted = info->mute;
    output->index = info->index;
    output->headphones = is_headphones(info);
    if (info->active_port && info->active_port->name) snprintf(output->port, sizeof output->port, "%s", info->active_port->name);
    output->found = 1;
}

static int is_at_zero(const Output *output) { return output->muted || pa_cvolume_max(&output->volume) <= NOTHING; }

// Of an output that is not known the room may hear it.
static int is_in_the_room(const Output *output) { return !output->found || (!is_at_zero(output) && !output->headphones); }

// The loudspeaker and the headphones of a laptop are one output, and each has its own volume: "<output>|<port>".
static int find_output(Server *server, const char *id, char name[256], Output *output) {
    snprintf(name, 256, "%s", id);
    char *port = strrchr(name, '|');
    if (port) *port++ = 0;
    finish(server, pa_context_get_sink_info_by_name(server->context, name, on_sink, output));
    return output->found && (!port || !strcmp(port, output->port));
}

char *versailles_win_default_output(int for_listening) {
    Server server = {0};
    if (!enter(&server)) return NULL;
    Defaults defaults = {0};
    Output output = {0};
    finish(&server, pa_context_get_server_info(server.context, on_server, &defaults));
    if (defaults.sink[0]) finish(&server, pa_context_get_sink_info_by_name(server.context, defaults.sink, on_sink, &output));
    leave(&server);
    // With no output at all the sound server puts one of its own that nobody hears: a named level is not for it.
    const int serves = for_listening ? !output.muted && !output.headphones : strcmp(defaults.sink, "auto_null") != 0;
    char *id = NULL;
    if (!output.found || !serves) return NULL;
    return asprintf(&id, output.port[0] ? "%s|%s" : "%s", defaults.sink, output.port) < 0 ? NULL : id;
}

int versailles_win_output_muted(const char *id) {
    Server server = {0};
    if (!id || !enter(&server)) return 0;
    Output output = {0};
    char name[256];
    const int found = find_output(&server, id, name, &output);
    leave(&server);
    return found && output.muted;
}

float versailles_win_output_volume(const char *id) {
    Server server = {0};
    if (!id || !enter(&server)) return -1;
    Output output = {0};
    char name[256];
    const int found = find_output(&server, id, name, &output);
    leave(&server);
    const pa_volume_t volume = pa_cvolume_max(&output.volume);
    return !found ? -1 : volume <= NOTHING ? 0 : (float)volume / PA_VOLUME_NORM;
}

static void on_done(pa_context *context, int success, void *data) {
    (void)context;
    *(int *)data = success;
}

int versailles_win_set_output_volume(const char *id, float level) {
    Server server = {0};
    if (!id || !(level >= 0) || !enter(&server)) return 0;
    Output output = {0};
    char name[256];
    int done = 0;
    const pa_volume_t volume = (pa_volume_t)lroundf(level * PA_VOLUME_NORM);
    // All its channels together: the balance between left and right stays.
    if (find_output(&server, id, name, &output) && pa_cvolume_scale(&output.volume, volume > NOTHING ? volume : NOTHING))
        finish(&server, pa_context_set_sink_volume_by_name(server.context, name, &output.volume, on_done, &done));
    leave(&server);
    return done;
}

int versailles_win_unmute_output(const char *id) {
    Server server = {0};
    if (!id || !enter(&server)) return 0;
    Output output = {0};
    char name[256];
    int done = 0;
    if (find_output(&server, id, name, &output)) finish(&server, pa_context_set_sink_mute_by_name(server.context, name, 0, on_done, &done));
    leave(&server);
    return done;
}

// ------------------------------------------------------------- programs ----

// A program may keep an output open all day and send nothing to it, as Discord does. Only listening to it tells, and that is done while
// somebody asks and a little after: there is a thread for it just then.
enum { MEASURED = 32, QUIET_MS = 1000, HELD_MS = 300, LATE_MS = 500, UNASKED_MS = 2000 };
// 1/1000 of full scale: what no loudspeaker makes a microphone hear.
#define FAINT 0.001f

// `since`: of its first sound. `last`: of its last one. `loud`: when it last was more than silence.
typedef struct { uint32_t index; int64_t since, last, loud; } Level;

static struct {
    pthread_mutex_t lock;
    int is_running, count;
    int64_t asked;
    Level all[MEASURED];
} levels = {.lock = PTHREAD_MUTEX_INITIALIZER};

typedef struct { int is_used; uint32_t index; pa_stream *stream; } Gauge;

static void close_gauge(Gauge *gauge) {
    if (gauge->stream) {
        pa_stream_disconnect(gauge->stream);
        pa_stream_unref(gauge->stream);
    }
    *gauge = (Gauge){0};
}

static void open_gauge(Server *server, Gauge *gauge, uint32_t index) {
    // Both sides: one may be the other upside down, and the two together would be silence.
    const pa_sample_spec format = {.format = PA_SAMPLE_FLOAT32NE, .rate = 8000, .channels = 2};
    const pa_buffer_attr sizes = {.maxlength = (uint32_t)-1, .tlength = (uint32_t)-1, .prebuf = (uint32_t)-1, .minreq = (uint32_t)-1,
                                  .fragsize = 400 * 2 * sizeof(float)};
    gauge->is_used = 1;
    gauge->index = index;
    gauge->stream = pa_stream_new(server->context, "Level", &format, NULL);
    // One that does not open measures nothing, and what is not measured counts as sound.
    if (gauge->stream && (pa_stream_set_monitor_stream(gauge->stream, index) < 0
        || pa_stream_connect_record(gauge->stream, NULL, &sizes, PA_STREAM_DONT_MOVE | PA_STREAM_ADJUST_LATENCY
                                    | PA_STREAM_DONT_INHIBIT_AUTO_SUSPEND) < 0)) {
        pa_stream_unref(gauge->stream);
        gauge->stream = NULL;
    }
}

static void read_gauge(const Gauge *gauge) {
    while (gauge->stream && pa_stream_get_state(gauge->stream) == PA_STREAM_READY && pa_stream_readable_size(gauge->stream) > 0) {
        const float *piece = NULL;
        size_t size = 0;
        if (pa_stream_peek(gauge->stream, (const void **)&piece, &size) < 0 || !size) return;
        float most = 0;
        for (size_t i = 0; piece && i < size / sizeof(float); ++i) most = fmaxf(most, fabsf(piece[i]));
        pa_stream_drop(gauge->stream);
        const int64_t now = now_ms();
        pthread_mutex_lock(&levels.lock);
        for (int i = 0; i < levels.count; ++i) {
            Level *level = &levels.all[i];
            if (level->index != gauge->index) continue;
            // After a hole it is measured anew.
            if (!level->since || now - level->last > LATE_MS) level->since = now;
            level->last = now;
            if (most > FAINT) level->loud = now;
        }
        pthread_mutex_unlock(&levels.lock);
    }
}

static void *measure(void *data) {
    (void)data;
    Server server = {0};
    Gauge gauges[MEASURED] = {0};
    int goes_on = enter(&server);
    const int entered = goes_on;
    while (1) {
        uint32_t wanted[MEASURED];
        pthread_mutex_lock(&levels.lock);
        if (!goes_on || now_ms() - levels.asked > UNASKED_MS) {
            levels.is_running = levels.count = 0;
            pthread_mutex_unlock(&levels.lock);
            break;
        }
        const int count = levels.count;
        for (int i = 0; i < count; ++i) wanted[i] = levels.all[i].index;
        pthread_mutex_unlock(&levels.lock);
        for (int i = 0; i < MEASURED; ++i) {
            int is_wanted = 0;
            for (int j = 0; j < count; ++j) is_wanted |= gauges[i].is_used && gauges[i].index == wanted[j];
            if (!is_wanted) close_gauge(&gauges[i]);
        }
        for (int j = 0; j < count; ++j) {
            Gauge *free_one = NULL;
            int is_there = 0;
            for (int i = 0; i < MEASURED; ++i) {
                is_there |= gauges[i].is_used && gauges[i].index == wanted[j];
                if (!gauges[i].is_used) free_one = &gauges[i];
            }
            if (!is_there && free_one) open_gauge(&server, free_one, wanted[j]);
        }
        goes_on = turn(&server, INT64_MAX) && PA_CONTEXT_IS_GOOD(pa_context_get_state(server.context));
        for (int i = 0; i < MEASURED; ++i) read_gauge(&gauges[i]);
    }
    for (int i = 0; i < MEASURED; ++i) close_gauge(&gauges[i]);
    if (entered) leave(&server);
    return NULL;
}

typedef struct {
    versailles_linux_program facts;
    uint32_t index, client, output, source;
    char box[256], binary[256], name[256];
} Program;

typedef struct { Program *all; int capacity, count, is_capturing; } Programs;

// What of `programs` was measured to be silence. What is not known yet is sound.
static void take_out_the_silent(Programs *programs) {
    const int64_t now = now_ms();
    Level asked[MEASURED];
    int count = 0;
    pthread_mutex_lock(&levels.lock);
    for (int i = 0; i < programs->count; ++i) {
        Program *program = &programs->all[i];
        if (program->facts.is_capturing || !program->facts.is_sound || count == MEASURED) continue;
        Level level = {.index = program->index};
        for (int j = 0; j < levels.count; ++j) if (levels.all[j].index == program->index) level = levels.all[j];
        const int is_loud = level.loud && now - level.loud <= HELD_MS;
        program->facts.is_measured = level.since && now - level.last < LATE_MS && (is_loud || level.last - level.since >= QUIET_MS);
        program->facts.is_sound = is_loud || !program->facts.is_measured;
        asked[count++] = level;
    }
    memcpy(levels.all, asked, sizeof asked);
    levels.count = count;
    levels.asked = now;
    if (count && !levels.is_running) {
        pthread_t thread;
        levels.is_running = pthread_create(&thread, NULL, measure, NULL) == 0;
        if (levels.is_running) pthread_detach(thread);
    }
    pthread_mutex_unlock(&levels.lock);
}

static void copy(char target[256], const char *text) { if (text && text[0]) snprintf(target, 256, "%s", text); }

// Whose it is. A program that talks to PipeWire itself says it in its connection and not in its sound; for the ones that come through
// the library of PulseAudio that connection is of the server's own process, and the number is the one the program gave. Inside a box
// (Flatpak) that number counts only there: the name of the box, which the server found by itself, is what tells.
static void take_identity(Program *program, const pa_proplist *said) {
    const char *own = pa_proplist_gets(said, PA_PROP_APPLICATION_PROCESS_ID), *seen = pa_proplist_gets(said, "pipewire.sec.pid");
    const char *way = pa_proplist_gets(said, "client.api"), *access = pa_proplist_gets(said, "pipewire.access");
    copy(program->box, pa_proplist_gets(said, "pipewire.access.portal.app_id"));
    copy(program->binary, pa_proplist_gets(said, PA_PROP_APPLICATION_PROCESS_BINARY));
    copy(program->name, pa_proplist_gets(said, PA_PROP_APPLICATION_NAME));
    const int is_seen = seen && !(way && !strcmp(way, "pipewire-pulse"));
    if (is_seen) program->facts.pid = (uint32_t)strtoul(seen, NULL, 10);
    else if (program->box[0] || (access && !strcmp(access, "flatpak"))) program->facts.pid = 0;
    else if (own) program->facts.pid = (uint32_t)strtoul(own, NULL, 10);
}

static void on_client(pa_context *context, const pa_client_info *info, int end, void *data) {
    (void)context;
    if (!end && info) take_identity(data, info->proplist);
}

static Program *add_program(Programs *programs, uint32_t index, uint32_t client, const pa_proplist *said) {
    if (programs->count >= programs->capacity) {
        Program *more = realloc(programs->all, (size_t)(programs->capacity + 32) * sizeof *more);
        if (!more) return NULL;
        programs->all = more;
        programs->capacity += 32;
    }
    Program *program = &programs->all[programs->count++];
    *program = (Program){.index = index, .client = client, .output = PA_INVALID_INDEX, .source = PA_INVALID_INDEX};
    program->facts.is_capturing = programs->is_capturing;
    take_identity(program, said);
    return program;
}

static void on_player(pa_context *context, const pa_sink_input_info *info, int end, void *data) {
    (void)context;
    if (end || !info) return;
    Program *program = add_program(data, info->index, info->client, info->proplist);
    if (!program) return;
    program->facts.is_running = !info->corked;
    program->facts.is_sound = is_audible(info);
    // The sounds of clicks and warnings are nobody's music, and are heard like any other.
    const char *role = pa_proplist_gets(info->proplist, PA_PROP_MEDIA_ROLE);
    program->facts.is_warning = role && strcmp(role, "event") == 0;
    program->output = info->sink;
}

static void on_recorded(pa_context *context, const pa_source_info *info, int end, void *data) {
    (void)context;
    if (!end && info && info->monitor_of_sink != PA_INVALID_INDEX) *(int *)data = 1;
}

static void on_listener(pa_context *context, const pa_source_output_info *info, int end, void *data) {
    (void)context;
    if (end || !info) return;
    Program *program = add_program(data, info->index, info->client, info->proplist);
    if (!program) return;
    program->facts.is_running = !info->corked;
    program->source = info->source;
}

int versailles_linux_programs(versailles_linux_program_callback on_program, void *context) {
    Server server = {0};
    if (!enter(&server)) return -1;
    Programs programs = {0};
    int is_known = finish(&server, pa_context_get_sink_input_info_list(server.context, on_player, &programs));
    programs.is_capturing = 1;
    is_known = is_known && finish(&server, pa_context_get_source_output_info_list(server.context, on_listener, &programs));
    int count = 0;
    for (int i = 0; is_known && i < programs.count; ++i) {
        Program program = programs.all[i];
        if (program.client != PA_INVALID_INDEX) is_known = finish(&server, pa_context_get_client_info(server.context, program.client, on_client, &program));
        // This one, and nothing in a box that has its number there.
        if (program.facts.pid == (uint32_t)getpid() && !program.box[0]) continue;
        // What records the computer itself, as the effects over all its sound do, does not hear the microphone.
        int is_monitor = 0;
        if (is_known && program.source != PA_INVALID_INDEX) finish(&server, pa_context_get_source_info_by_index(server.context, program.source, on_recorded, &is_monitor));
        if (is_monitor) continue;
        // Each may come out somewhere else.
        Output output = {0};
        if (is_known && program.output != PA_INVALID_INDEX) is_known = finish(&server, pa_context_get_sink_info_by_index(server.context, program.output, on_sink, &output));
        program.facts.is_in_the_room = is_in_the_room(&output);
        programs.all[count++] = program;
    }
    leave(&server);
    if (is_known) {
        programs.count = count;
        take_out_the_silent(&programs);
        for (int i = 0; on_program && i < count; ++i) {
            Program *program = &programs.all[i];
            program->facts.box = program->box;
            program->facts.binary = program->binary;
            program->facts.name = program->name;
            on_program(&program->facts, context);
        }
    }
    free(programs.all);
    return is_known ? count : -1;
}

int versailles_linux_has_sound_server(void) {
    Server server = {0};
    const int is_there = enter(&server);
    if (is_there) leave(&server);
    return is_there;
}

// ----------------------------------------------------------------- input ----

typedef struct {
    atomic_int stop, is_muted;
    atomic_int_least64_t latency;
    pthread_t thread;
    versailles_linux_audio_calls calls;
    void *context;
} Input;

// What the computer plays, next to what the microphone hears. It is listened to only while something plays through a
// loudspeaker; the sound server says when that begins, and nothing asks for it.
enum { RATE = 16000, BLOCK = 256, AHEAD = 2 * BLOCK, PATIENCE = 8 * BLOCK, KEPT = 32 * BLOCK };

typedef struct {
    pa_stream *stream;
    char sink[256];
    // Something began, ended or changed, and maybe the microphone: another was chosen, or this one was muted.
    int look, chosen;
    int64_t quiet_since;
    float volume;
    int loudspeaker;
    // Something is sent to the output in use, and it makes its sound heard in the room.
    int comes_out;
    // Something comes out in the room through another output, and is not in what is compared.
    int elsewhere;
    // What played and waits for its echo, and what was heard and waits for what played.
    float left[KEPT], right[KEPT];
    int16_t heard[PATIENCE + BLOCK];
    uint64_t ended[PATIENCE / BLOCK + 1];
    size_t played, waiting;
    // To be thrown away as it comes: what it belongs with was handed on already.
    size_t late;
    int began;
} Played;

static void on_change(pa_context *context, pa_subscription_event_type_t type, uint32_t index, void *data) {
    (void)context; (void)index;
    Played *played = data;
    const pa_subscription_event_type_t of = type & PA_SUBSCRIPTION_EVENT_FACILITY_MASK;
    if (of != PA_SUBSCRIPTION_EVENT_SOURCE) played->look = 1;
    if (of == PA_SUBSCRIPTION_EVENT_SOURCE || of == PA_SUBSCRIPTION_EVENT_SERVER) played->chosen = 1;
}

// The outputs that something is sent to, be it silence just now: it may have been more a moment ago. `more`: there is no room for them all.
typedef struct { int count, more; uint32_t outputs[16]; } Sounds;

static void on_sound(pa_context *context, const pa_sink_input_info *info, int end, void *data) {
    (void)context;
    Sounds *sounds = data;
    if (end || !info || !is_audible(info)) return;
    for (int i = 0; i < sounds->count; ++i) if (sounds->outputs[i] == info->sink) return;
    if (sounds->count < 16) sounds->outputs[sounds->count++] = info->sink; else sounds->more = 1;
}

// What nobody can tell may be heard.
static int is_heard_elsewhere(Server *server, const Sounds *sounds, const Output *chosen) {
    if (sounds->more) return 1;
    for (int i = 0; i < sounds->count; ++i) {
        if (chosen->found && sounds->outputs[i] == chosen->index) continue;
        Output output = {0};
        finish(server, pa_context_get_sink_info_by_index(server->context, sounds->outputs[i], on_sink, &output));
        if (is_in_the_room(&output)) return 1;
    }
    return 0;
}

// The oldest that waits goes on.
static void go_on(Input *input, Played *played, int is_compared) {
    input->calls.on_block(played->heard, is_compared ? played->left : NULL, is_compared ? played->right : NULL, played->volume,
                    played->stream ? played->loudspeaker : 0, played->comes_out, played->elsewhere, played->ended[0], input->context);
    if (is_compared) {
        played->played -= BLOCK;
        memmove(played->left, played->left + BLOCK, played->played * sizeof(float));
        memmove(played->right, played->right + BLOCK, played->played * sizeof(float));
    }
    played->waiting -= BLOCK;
    memmove(played->heard, played->heard + BLOCK, played->waiting * sizeof(int16_t));
    memmove(played->ended, played->ended + 1, played->waiting / BLOCK * sizeof played->ended[0]);
}

static void stop_comparing(Played *played) {
    if (played->stream) {
        pa_stream_disconnect(played->stream);
        pa_stream_unref(played->stream);
    }
    played->stream = NULL;
    played->played = played->late = 0;
    played->began = 0;
    played->quiet_since = 0;
}

static void look_at_what_plays(Server *server, Played *played) {
    Defaults defaults = {0};
    Output output = {0};
    Sounds sounds = {0};
    sounds.more = !finish(server, pa_context_get_sink_input_info_list(server->context, on_sound, &sounds)) || sounds.more;
    if (sounds.count) finish(server, pa_context_get_server_info(server->context, on_server, &defaults));
    if (defaults.sink[0]) finish(server, pa_context_get_sink_info_by_name(server->context, defaults.sink, on_sink, &output));
    played->elsewhere = is_heard_elsewhere(server, &sounds, &output);
    const float volume = output.found && !is_at_zero(&output) ? (float)pa_sw_volume_to_linear(pa_cvolume_max(&output.volume)) : 0;
    played->comes_out = volume > 0 && !output.headphones;
    if (!played->comes_out) {
        if (played->stream && !played->quiet_since) played->quiet_since = now_ms();
        return;
    }
    played->quiet_since = 0;
    if (strcmp(played->sink, defaults.sink) != 0) {
        stop_comparing(played);
        memcpy(played->sink, defaults.sink, sizeof played->sink);
    }
    played->volume = volume;
    if (played->stream) return;
    // The two sounds do not begin together, each time by a little more or less.
    ++played->loudspeaker;
    char monitor[sizeof defaults.sink + 8];
    strcat(strcpy(monitor, defaults.sink), ".monitor");
    const pa_sample_spec format = {.format = PA_SAMPLE_FLOAT32NE, .rate = RATE, .channels = 2};
    const pa_buffer_attr sizes = {.maxlength = (uint32_t)-1, .tlength = (uint32_t)-1, .prebuf = (uint32_t)-1, .minreq = (uint32_t)-1,
                                  .fragsize = BLOCK * 2 * sizeof(float)};
    played->stream = pa_stream_new(server->context, "Own sound", &format, NULL);
    if (played->stream && pa_stream_connect_record(played->stream, monitor, &sizes, PA_STREAM_DONT_MOVE | PA_STREAM_ADJUST_LATENCY) < 0)
        stop_comparing(played);
}

static void take_what_played(Played *played) {
    while (played->stream && pa_stream_get_state(played->stream) == PA_STREAM_READY && pa_stream_readable_size(played->stream) > 0) {
        const float *piece = NULL;
        size_t size = 0;
        if (pa_stream_peek(played->stream, (const void **)&piece, &size) < 0 || !size) break;
        // What is heard now is compared with what plays a little later: an echo never comes before its sound, however the two
        // are delivered.
        if (!played->began) played->late = played->waiting < AHEAD ? AHEAD - played->waiting : 0;
        played->began = 1;
        for (size_t i = 0; i < size / (2 * sizeof(float)); ++i) {
            if (played->late) { --played->late; continue; }
            // Nobody took it for half a second.
            if (played->played == KEPT) played->played = 0;
            played->left[played->played] = piece ? piece[2 * i] : 0;
            played->right[played->played++] = piece ? piece[2 * i + 1] : 0;
        }
        pa_stream_drop(played->stream);
    }
    if (played->stream && !PA_STREAM_IS_GOOD(pa_stream_get_state(played->stream))) stop_comparing(played);
}

static void compare(Input *input, Played *played, const int16_t *samples, uint64_t ended_at) {
    if (played->quiet_since && now_ms() - played->quiet_since > 3000) stop_comparing(played);
    played->ended[played->waiting / BLOCK] = ended_at;
    memcpy(played->heard + played->waiting, samples, BLOCK * sizeof *samples);
    played->waiting += BLOCK;
    while (played->waiting >= BLOCK) {
        const int is_compared = played->played >= BLOCK;
        // The microphone never waits long for the other sound.
        if (!is_compared && played->began && played->waiting < PATIENCE) return;
        if (!is_compared && played->began) played->late += BLOCK;
        go_on(input, played, is_compared);
    }
}

// A microphone while it is open.
typedef struct {
    pa_stream *stream;
    char name[256];
    int64_t deadline, began;
    int has_sound;
} Ear;

static void close_ear(Ear *ear) {
    if (ear->stream) {
        pa_stream_disconnect(ear->stream);
        pa_stream_unref(ear->stream);
    }
    *ear = (Ear){0};
}

static int open_ear(Server *server, Ear *ear, const char *name) {
    const pa_sample_spec format = {.format = PA_SAMPLE_S16NE, .rate = RATE, .channels = 1};
    const pa_buffer_attr sizes = {.maxlength = (uint32_t)-1, .tlength = (uint32_t)-1, .prebuf = (uint32_t)-1, .minreq = (uint32_t)-1,
                                  .fragsize = BLOCK * sizeof(int16_t)};
    *ear = (Ear){0};
    ear->stream = pa_stream_new(server->context, "Voice", &format, NULL);
    // Not moved: when a microphone is unplugged, the sound server would go on with what the computer itself plays, and a video
    // would be taken for the person. The library's simple way to record cannot say so.
    if (!ear->stream || pa_stream_connect_record(ear->stream, name, &sizes, PA_STREAM_DONT_MOVE | PA_STREAM_ADJUST_LATENCY
                                                 | PA_STREAM_INTERPOLATE_TIMING | PA_STREAM_AUTO_TIMING_UPDATE) < 0) {
        close_ear(ear);
        return 0;
    }
    snprintf(ear->name, sizeof ear->name, "%s", name);
    // A microphone sends sound all the time, silence too. One that is gone just stops, and nobody says so; a wireless one takes a
    // while to begin.
    ear->deadline = now_ms() + 5000;
    return 1;
}

static int is_good(const Ear *ear) {
    return ear->stream && PA_STREAM_IS_GOOD(pa_stream_get_state(ear->stream)) && now_ms() <= ear->deadline;
}

static int has_something(const Ear *ear) {
    return ear->stream && pa_stream_get_state(ear->stream) == PA_STREAM_READY && pa_stream_readable_size(ear->stream) > 0;
}

static int64_t length_of(size_t samples) { return (int64_t)samples * 1000000000 / RATE; }

static int64_t slowly(int64_t difference) {
    const int64_t step = difference / 16;
    return step > 1000000 ? 1000000 : step < -1000000 ? -1000000 : step;
}

// When the next sample was heard, by what the server says of its age. 0: it does not say.
static int64_t told_by(const Ear *ear, int64_t now) {
    pa_usec_t age = 0;
    int is_ahead = 0;
    return pa_stream_get_latency(ear->stream, &age, &is_ahead) >= 0 && !is_ahead && age < 10000000 ? now - (int64_t)age * 1000 : 0;
}

typedef struct {
    int16_t samples[BLOCK];
    size_t filled;
    versailles_linux_audio_line line;
    // By the microphone before this one, when there was one.
    int64_t heard_until;
    int has_moved;
} Piece;

// The server says how old the samples are, a little more or less each time: that moves the line slowly, and the moments of the words
// stay even. A start, a hole and another opinion of the server move it at once. What comes out never goes back, not even when a
// microphone gives its place to a faster one: that one begins with the delay of the first, which goes away slowly.
void versailles_linux_audio_line_goes_on(versailles_linux_audio_line *line, int64_t now, int64_t length, int64_t told) {
    const int64_t latest = now - length, heard = told && told < latest ? told : latest, last = line->next + line->delay;
    if (!line->has_begun || (told && (!line->is_told || llabs(heard - line->next) > 60000000))) {
        if (line->has_begun || !line->next) line->delay = (last > latest ? last : latest) - heard;
        line->next = heard;
    } else {
        if (told) line->next += slowly(heard - line->next);
        line->delay += slowly(latest - line->next - line->delay);
    }
    line->has_begun = 1;
    line->is_told |= told != 0;
}

// Of the `count` samples about to be read.
static void date(Ear *ear, Piece *piece, size_t count) {
    const int64_t now = (int64_t)versailles_win_host_time();
    versailles_linux_audio_line_goes_on(&piece->line, now, length_of(count), told_by(ear, now));
    if (!ear->has_sound) ear->began = now_ms();
    ear->has_sound = 1;
    ear->deadline = now_ms() + 1000;
}

static void read_ear(Input *input, Ear *ear, Played *played, Piece *piece) {
    while (has_something(ear)) {
        const int16_t *sound = NULL;
        size_t size = 0, read = 0;
        if (pa_stream_peek(ear->stream, (const void **)&sound, &size) < 0 || !size) return;
        const size_t count = size / sizeof *sound;
        date(ear, piece, count);
        const int64_t begins = piece->line.next;
        if (piece->has_moved) input->calls.on_moved(begins > piece->heard_until ? begins - piece->heard_until : 0, input->context);
        piece->has_moved = 0;
        // Both were open for a moment: that part was told already.
        if (piece->heard_until > begins) read = (size_t)((piece->heard_until - begins) * RATE / 1000000000);
        while (read < count) {
            const size_t part = count - read < BLOCK - piece->filled ? count - read : BLOCK - piece->filled;
            // A hole in the recording has a length and no sound.
            if (sound) memcpy(piece->samples + piece->filled, sound + read, part * sizeof *sound);
            else memset(piece->samples + piece->filled, 0, part * sizeof *sound);
            read += part;
            piece->filled = (piece->filled + part) % BLOCK;
            if (!piece->filled) compare(input, played, piece->samples, (uint64_t)(begins + length_of(read) + piece->line.delay));
        }
        piece->line.next += length_of(count);
        atomic_store(&input->latency, piece->line.delay > 0 ? piece->line.delay : 0);
        pa_stream_drop(ear->stream);
    }
}

// What waited for what played goes on without it.
static void stop_waiting(Input *input, Played *played) {
    while (played->waiting >= BLOCK) go_on(input, played, 0);
}

static int32_t why_not(const Server *server) {
    if (!PA_CONTEXT_IS_GOOD(pa_context_get_state(server->context))) return VERSAILLES_WIN_AUDIO_ERR_CAPTURE_SERVICE;
    switch (pa_context_errno(server->context)) {
        case PA_ERR_ACCESS: return VERSAILLES_WIN_AUDIO_ERR_ACCESS_DENIED;
        case PA_ERR_BUSY: return VERSAILLES_WIN_AUDIO_ERR_IN_USE;
        case PA_ERR_NOENTITY: return VERSAILLES_WIN_AUDIO_ERR_NO_DEVICE;
        default: return VERSAILLES_WIN_AUDIO_ERR_START;
    }
}

// Of a microphone that never gave sound.
static int32_t why_silent(const Server *server, const Ear *ear) {
    switch (pa_stream_get_state(ear->stream)) {
        case PA_STREAM_READY: return VERSAILLES_LINUX_AUDIO_ERR_NO_SOUND;
        case PA_STREAM_CREATING: return VERSAILLES_WIN_AUDIO_ERR_WAIT;
        default: return why_not(server);
    }
}

// The one there is now. When one goes away the server may take a moment to say which that is.
static int32_t open_the_chosen(Input *input, Server *server, Ear *ear) {
    Microphone microphone = {0};
    for (int attempt = 0; attempt < 3 && !atomic_load(&input->stop); ++attempt) {
        const int64_t until = now_ms() + 150;
        while (attempt && turn(server, until)) {}
        if (find_microphone(server, &microphone) && open_ear(server, ear, microphone.name)) {
            atomic_store(&input->is_muted, microphone.is_muted);
            return VERSAILLES_WIN_AUDIO_ERR_NONE;
        }
    }
    return microphone.name[0] ? why_not(server)
        : PA_CONTEXT_IS_GOOD(pa_context_get_state(server->context)) ? VERSAILLES_WIN_AUDIO_ERR_NO_DEVICE : VERSAILLES_WIN_AUDIO_ERR_CAPTURE_SERVICE;
}

// The person chose another one, or muted this one.
static void look_at_the_choice(Input *input, Server *server, const Ear *ear, Ear *next) {
    Microphone microphone;
    if (!find_microphone(server, &microphone)) return;
    atomic_store(&input->is_muted, microphone.is_muted);
    const int is_heard = strcmp(microphone.name, ear->name) == 0;
    if (next->stream && (is_heard || strcmp(microphone.name, next->name) != 0)) close_ear(next);
    if (!is_heard && !next->stream) open_ear(server, next, microphone.name);
}

// The other gives sound, and the one that is heard has told all it heard before that: it does not wait long for it.
static int may_change(const Piece *piece, const Ear *next) {
    if (!has_something(next)) return 0;
    const int64_t now = (int64_t)versailles_win_host_time(), begins = told_by(next, now);
    return begins && (piece->line.next >= begins || now - begins > 200000000);
}

static void *listen_to_microphone(void *data) {
    Input *input = data;
    Played *played = calloc(1, sizeof *played);
    Server server = {0};
    // The one that is heard, and the one that takes its place once it gives sound: until then nothing is lost.
    Ear ear = {0}, next = {0};
    Piece piece = {0};
    int failed = 0, is_open = 0;
    const int entered = played && enter(&server);
    int32_t why = entered ? open_the_chosen(input, &server, &ear) : VERSAILLES_WIN_AUDIO_ERR_CAPTURE_SERVICE;
    if (!why && ear.stream) {
        played->look = 1;
        pa_context_set_subscribe_callback(server.context, on_change, played);
        pa_operation *asked = pa_context_subscribe(server.context, PA_SUBSCRIPTION_MASK_SINK_INPUT | PA_SUBSCRIPTION_MASK_SINK
                                                   | PA_SUBSCRIPTION_MASK_SOURCE | PA_SUBSCRIPTION_MASK_SERVER, NULL, NULL);
        if (asked) pa_operation_unref(asked);
    }
    while (!why && !atomic_load(&input->stop)) {
        turn(&server, ear.deadline);
        if (!PA_CONTEXT_IS_GOOD(pa_context_get_state(server.context))) {
            why = VERSAILLES_WIN_AUDIO_ERR_CAPTURE_SERVICE;
            break;
        }
        if (!is_open && pa_stream_get_state(ear.stream) == PA_STREAM_READY) {
            is_open = 1;
            input->calls.on_open(input->context);
        }
        if (played->chosen) {
            played->chosen = 0;
            look_at_the_choice(input, &server, &ear, &next);
        }
        if (played->look) {
            played->look = 0;
            look_at_what_plays(&server, played);
        }
        take_what_played(played);
        read_ear(input, &ear, played, &piece);
        if (next.stream && !is_good(&next)) close_ear(&next);
        const int is_gone = !is_good(&ear);
        if (!is_gone && !may_change(&piece, &next)) continue;
        // One that took the place of another may go away too as it opens: there may be a third.
        const int is_lost = piece.has_moved && !PA_STREAM_IS_GOOD(pa_stream_get_state(ear.stream));
        if (!next.stream && !ear.has_sound && !is_lost) {
            why = why_silent(&server, &ear);
            break;
        }
        // Three in a row that went away in less than a second: none works. One that the person changed for another did.
        failed = !is_gone || (ear.has_sound && now_ms() - ear.began > 1000) ? 0 : failed + 1;
        if (ear.has_sound) piece.heard_until = piece.line.next;
        piece.line.has_begun = piece.line.is_told = 0;
        piece.has_moved = 1;
        // What played is another way from this one, and is to be learned again.
        stop_waiting(input, played);
        stop_comparing(played);
        played->look = 1;
        close_ear(&ear);
        if (failed == 3) why = VERSAILLES_WIN_AUDIO_ERR_DISCONNECTED;
        else if (next.stream) {
            ear = next;
            next = (Ear){0};
        } else why = open_the_chosen(input, &server, &ear);
        if (!why && !ear.stream) break;
    }
    if (!why && ear.stream) {
        // What was said until the stop still goes.
        pa_mainloop_iterate(server.loop, 0, NULL);
        read_ear(input, &ear, played, &piece);
    }
    if (played) {
        stop_waiting(input, played);
        stop_comparing(played);
    }
    close_ear(&next);
    close_ear(&ear);
    if (entered) leave(&server);
    free(played);
    input->calls.on_end(atomic_load(&input->stop) ? VERSAILLES_WIN_AUDIO_ERR_NONE : why, input->context);
    return NULL;
}

void *versailles_linux_audio_input_start(const versailles_linux_audio_calls *calls, void *context) {
    Input *input = calloc(1, sizeof *input);
    if (!input) return NULL;
    input->calls = *calls;
    input->context = context;
    if (pthread_create(&input->thread, NULL, listen_to_microphone, input) == 0) return input;
    free(input);
    return NULL;
}

int64_t versailles_win_audio_input_latency(void *handle) { return handle ? atomic_load(&((Input *)handle)->latency) : 0; }

int versailles_linux_audio_input_is_muted(void *handle) { return handle && atomic_load(&((Input *)handle)->is_muted); }

void versailles_win_audio_input_stop(void *handle) {
    Input *input = handle;
    if (!input) return;
    atomic_store(&input->stop, 1);
    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += 5;
    // A device that holds the thread for longer than that keeps what the thread reads when it comes back.
    if (pthread_timedjoin_np(input->thread, NULL, &deadline) == 0) free(input);
    else pthread_detach(input->thread);
}

void *versailles_win_audio_input_start(int rate, int channels, int piece_ms, versailles_win_microphone_finder find, void *find_context,
                                       versailles_win_audio_chunk_callback on_chunk, versailles_win_audio_error_callback on_error, void *context,
                                       int voice_processing) {
    (void)rate; (void)channels; (void)piece_ms; (void)find; (void)find_context; (void)on_chunk; (void)on_error; (void)context;
    (void)voice_processing;
    return NULL;
}

int versailles_win_audio_input_wait_open(void *handle, int timeout_ms, int32_t *out_error, int32_t *out_hr) {
    (void)handle; (void)timeout_ms;
    *out_error = VERSAILLES_WIN_AUDIO_ERR_INIT;
    *out_hr = 0;
    return 0;
}

void versailles_win_audio_input_device_changed(void *handle) { (void)handle; }

// ---------------------------------------------------------------- output ----

typedef struct {
    atomic_int stop;
    pthread_mutex_t mutex;
    pa_simple *stream;
    size_t channels, piece;
} Speakers;

void *versailles_win_audio_output_open(int rate, int channels) {
    if (rate <= 0 || channels <= 0 || channels > PA_CHANNELS_MAX) return NULL;
    const pa_sample_spec format = {.format = PA_SAMPLE_S16NE, .rate = (uint32_t)rate, .channels = (uint8_t)channels};
    // 200 ms ahead, and it starts with the first sound: a short reply would never fill the wait there is otherwise.
    const pa_buffer_attr sizes = {.maxlength = (uint32_t)-1, .tlength = (uint32_t)pa_usec_to_bytes(200000, &format), .prebuf = 0,
                                  .minreq = (uint32_t)-1, .fragsize = (uint32_t)-1};
    Speakers *speakers = calloc(1, sizeof *speakers);
    if (!speakers) return NULL;
    speakers->stream = pa_simple_new(NULL, "Versailles", PA_STREAM_PLAYBACK, NULL, "Reply", &format, NULL, &sizes, NULL);
    if (!speakers->stream) {
        free(speakers);
        return NULL;
    }
    pthread_mutex_init(&speakers->mutex, NULL);
    speakers->channels = (size_t)channels;
    speakers->piece = (size_t)(rate / 20 > 0 ? rate / 20 : 1) * (size_t)channels; // 50 ms: how long a stop may wait
    return speakers;
}

int versailles_win_audio_output_write(void *handle, const int16_t *samples, size_t sample_count) {
    Speakers *speakers = handle;
    if (!speakers || !samples) return -1;
    const size_t count = sample_count - sample_count % speakers->channels;
    for (size_t written = 0; written < count;) {
        const size_t piece = count - written < speakers->piece ? count - written : speakers->piece;
        pthread_mutex_lock(&speakers->mutex);
        const int done = !atomic_load(&speakers->stop)
            && pa_simple_write(speakers->stream, samples + written, piece * sizeof *samples, NULL) >= 0;
        pthread_mutex_unlock(&speakers->mutex);
        if (!done) return -1;
        written += piece;
    }
    return (int)count;
}

void versailles_win_audio_output_drain(void *handle) {
    Speakers *speakers = handle;
    if (!speakers) return;
    pthread_mutex_lock(&speakers->mutex);
    const pa_usec_t left = atomic_load(&speakers->stop) ? 0 : pa_simple_get_latency(speakers->stream, NULL);
    pthread_mutex_unlock(&speakers->mutex);
    // Not the library's own wait, which a stop could not end. An answer of an error is an enormous time.
    const int64_t deadline = now_ms() + (left < 2000000 ? (int64_t)(left / 1000) + 30 : 300);
    while (!atomic_load(&speakers->stop) && now_ms() < deadline) nap(10);
}

void versailles_win_audio_output_stop(void *handle) {
    Speakers *speakers = handle;
    if (!speakers) return;
    atomic_store(&speakers->stop, 1);
    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += 1;
    // A sound server that does not answer holds the thread that writes: nothing of it sounds, and nobody else is held.
    if (pthread_mutex_timedlock(&speakers->mutex, &deadline) != 0) return;
    pa_simple_flush(speakers->stream, NULL);
    pthread_mutex_unlock(&speakers->mutex);
}

void versailles_win_audio_output_close(void *handle) {
    Speakers *speakers = handle;
    if (!speakers) return;
    versailles_win_audio_output_stop(speakers);
    pa_simple_free(speakers->stream);
    pthread_mutex_destroy(&speakers->mutex);
    free(speakers);
}
