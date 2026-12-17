// Flash side of the game: the SWF host calls these exports once per frame.
#include <SDL3/SDL.h>
#define SDL_MAIN_NOIMPL
#define SDL_MAIN_USE_CALLBACKS
#include <SDL3/SDL_main.h>
#include <cstdlib>

#define FLASH_EXPORT(name) extern "C" __attribute__((export_name(#name))) auto name

extern "C" int MxFlashReadAudio(float* p_out, int p_frames);

static void* g_appState = nullptr;

static SDL_Window* Window()
{
	int count = 0;
	SDL_Window** windows = SDL_GetWindows(&count);
	SDL_Window* window = count ? windows[0] : nullptr;
	SDL_free(windows);
	return window;
}

// Returns an SDL_AppResult: 0 continue, 1 quit, 2 failure.
FLASH_EXPORT(isle_init)()->int
{
	static char name[] = "isle", ini[] = "--ini", path[] = "/isle/save/isle.ini";
	static char* argv[] = {name, ini, path, nullptr};
	SDL_SetHint(SDL_HINT_VIDEO_DRIVER, "dummy");
	SDL_SetHint(SDL_HINT_AUDIO_DRIVER, "dummy");
	return SDL_AppInit(&g_appState, 3, argv);
}

FLASH_EXPORT(isle_frame)()->int
{
	SDL_Event event;
	while (SDL_PollEvent(&event)) {
		SDL_AppResult result = SDL_AppEvent(g_appState, &event);
		if (result != SDL_APP_CONTINUE) {
			return result;
		}
	}
	return SDL_AppIterate(g_appState);
}

// out[0..3] = pixels, width, height, pitch
FLASH_EXPORT(isle_framebuffer)(int* p_out)->int
{
	SDL_Window* window = Window();
	SDL_Surface* surface = window ? SDL_GetWindowSurface(window) : nullptr;
	if (!surface) {
		return 0;
	}
	p_out[0] = (int) (intptr_t) surface->pixels;
	p_out[1] = surface->w;
	p_out[2] = surface->h;
	p_out[3] = surface->pitch;
	return surface->format;
}

FLASH_EXPORT(isle_mouse_motion)(float x, float y, float xrel, float yrel, int buttons)->void
{
	SDL_Event event = {};
	event.type = SDL_EVENT_MOUSE_MOTION;
	event.motion.windowID = SDL_GetWindowID(Window());
	event.motion.state = buttons;
	event.motion.x = x;
	event.motion.y = y;
	event.motion.xrel = xrel;
	event.motion.yrel = yrel;
	SDL_PushEvent(&event);
}

FLASH_EXPORT(isle_mouse_button)(float x, float y, int button, int down)->void
{
	SDL_Event event = {};
	event.type = down ? SDL_EVENT_MOUSE_BUTTON_DOWN : SDL_EVENT_MOUSE_BUTTON_UP;
	event.button.windowID = SDL_GetWindowID(Window());
	event.button.button = button;
	event.button.down = down != 0;
	event.button.clicks = 1;
	event.button.x = x;
	event.button.y = y;
	SDL_PushEvent(&event);
}

FLASH_EXPORT(isle_key)(int key, int scancode, int down, int repeat)->void
{
	SDL_Event event = {};
	event.type = down ? SDL_EVENT_KEY_DOWN : SDL_EVENT_KEY_UP;
	event.key.windowID = SDL_GetWindowID(Window());
	event.key.key = key;
	event.key.scancode = (SDL_Scancode) scancode;
	event.key.down = down != 0;
	event.key.repeat = repeat != 0;
	SDL_PushEvent(&event);
}

// Writes interleaved stereo floats and returns the number of frames produced.
FLASH_EXPORT(isle_audio)(float* p_out, int p_frames)->int
{
	return MxFlashReadAudio(p_out, p_frames);
}

FLASH_EXPORT(isle_alloc)(int size)->void*
{
	return malloc(size);
}

// wasi-sdk ships no exception runtime; the game only throws on unrecoverable errors.
extern "C" void* __cxa_allocate_exception(unsigned long size)
{
	return malloc(size);
}

extern "C" void __cxa_throw(void*, void*, void (*)(void*))
{
	SDL_Log("Unhandled C++ exception");
	abort();
}
