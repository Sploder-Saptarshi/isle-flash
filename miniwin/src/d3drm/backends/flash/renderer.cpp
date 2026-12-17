#include "d3drmrenderer_flash.h"
#include "ddsurface_impl.h"
#include "mathutils.h"

#include <algorithm>
#include <cstring>

MeshCache UploadMesh(const MeshGroup& meshGroup);

bool Direct3DRMFlashRenderer::s_available = false;

// For platform.cpp, which does not see miniwin's internal headers.
void FlashEnableStage3D()
{
	Direct3DRMFlashRenderer::s_available = true;
}

// Opcodes shared with flash/host/Gpu.as.
enum {
	GPU_TEXTURE = 1,
	GPU_MESH,
	GPU_CLEAR,
	GPU_BEGIN_3D,
	GPU_DRAW,
	GPU_BLEND,
	GPU_IMAGE,
	GPU_FREE_TEXTURE,
	GPU_FREE_MESH,
	GPU_PRESENT,
};

// Drained by the host after every game frame.
std::vector<Uint32> g_flashCommands;

static void Put(Uint32 word)
{
	g_flashCommands.push_back(word);
}

static void PutFloat(float value)
{
	Uint32 word;
	memcpy(&word, &value, sizeof(word));
	Put(word);
}

static void PutVector(float x, float y, float z, float w)
{
	PutFloat(x);
	PutFloat(y);
	PutFloat(z);
	PutFloat(w);
}

// Appends size bytes, padded to a whole word, and returns where they go.
static void* PutBytes(size_t size)
{
	size_t at = g_flashCommands.size();
	g_flashCommands.resize(at + (size + 3) / 4);
	return &g_flashCommands[at];
}

static int NextPowerOfTwo(int value)
{
	int result = 1;
	while (result < value && result < 2048) {
		result <<= 1;
	}
	return result;
}

Direct3DRMFlashRenderer::Direct3DRMFlashRenderer(DWORD width, DWORD height, D3DLightingModel lightingModel)
	: m_lightingModel(lightingModel)
{
	SDL_Log("Renderer: Stage3D");
	m_virtualWidth = width;
	m_virtualHeight = height;
	ViewportTransform viewportTransform = {1.0f, 0.0f, 0.0f};
	Resize(width, height, viewportTransform);
}

void Direct3DRMFlashRenderer::PushLights(const SceneLight* lights, size_t count)
{
	m_lights.clear();
	m_ambient = {0, 0, 0, 0};
	for (size_t i = 0; i < count; ++i) {
		const SceneLight& light = lights[i];
		if (light.positional == 0.0f && light.directional == 0.0f) {
			m_ambient.r += light.color.r;
			m_ambient.g += light.color.g;
			m_ambient.b += light.color.b;
		}
		else if (m_lights.size() < 3) {
			m_lights.push_back(light);
		}
	}
}

void Direct3DRMFlashRenderer::SetProjection(const D3DRMMATRIX4D& projection, D3DVALUE front, D3DVALUE back)
{
	memcpy(m_projection, projection, sizeof(D3DRMMATRIX4D));
}

// 2D surfaces are padded to power-of-two sizes; 3D textures, which repeat, are
// resampled instead.
void Direct3DRMFlashRenderer::Upload(Uint32 id, SDL_Surface* source, bool isUI)
{
	SDL_Surface* surface = SDL_ConvertSurface(source, SDL_PIXELFORMAT_BGRA32);
	Texture& texture = m_textures[id];
	texture.width = surface->w;
	texture.height = surface->h;
	texture.potWidth = NextPowerOfTwo(surface->w);
	texture.potHeight = NextPowerOfTwo(surface->h);

	Put(GPU_TEXTURE);
	Put(id);
	Put(texture.potWidth);
	Put(texture.potHeight);
	Uint32* out = static_cast<Uint32*>(PutBytes(texture.potWidth * texture.potHeight * 4));

	SDL_LockSurface(surface);
	for (int y = 0; y < texture.potHeight; ++y, out += texture.potWidth) {
		int sy = isUI ? y : y * surface->h / texture.potHeight;
		if (sy >= surface->h) {
			continue;
		}
		const Uint32* in = reinterpret_cast<const Uint32*>(static_cast<Uint8*>(surface->pixels) + sy * surface->pitch);
		if (isUI || texture.potWidth == surface->w) {
			memcpy(out, in, std::min(surface->w, texture.potWidth) * 4);
		}
		else {
			for (int x = 0; x < texture.potWidth; ++x) {
				out[x] = in[x * surface->w / texture.potWidth];
			}
		}
	}
	SDL_UnlockSurface(surface);
	SDL_DestroySurface(surface);
}

void Direct3DRMFlashRenderer::AddTextureDestroyCallback(Uint32 id, IDirect3DRMTexture* texture)
{
	RegisterDestroyCallback(texture, id, [](Direct3DRMRenderer* renderer, Uint32 textureId) {
		static_cast<Direct3DRMFlashRenderer*>(renderer)->m_textures[textureId].texture = nullptr;
		Put(GPU_FREE_TEXTURE);
		Put(textureId);
	});
}

Uint32 Direct3DRMFlashRenderer::GetTextureId(IDirect3DRMTexture* iTexture, bool isUI, float scaleX, float scaleY)
{
	auto texture = static_cast<Direct3DRMTextureImpl*>(iTexture);
	auto surface = static_cast<DirectDrawSurfaceImpl*>(texture->m_surface);

	Uint32 free = m_textures.size();
	for (Uint32 i = 0; i < m_textures.size(); ++i) {
		if (m_textures[i].texture == texture) {
			if (m_textures[i].version != texture->m_version) {
				m_textures[i].version = texture->m_version;
				Upload(i, surface->m_surface, isUI);
			}
			return i;
		}
		if (!m_textures[i].texture && free == m_textures.size()) {
			free = i;
		}
	}

	if (free == m_textures.size()) {
		m_textures.push_back({});
	}
	m_textures[free].texture = texture;
	m_textures[free].version = texture->m_version;
	Upload(free, surface->m_surface, isUI);
	AddTextureDestroyCallback(free, texture);
	return free;
}

static void PutMesh(Uint32 id, const MeshCache& mesh)
{
	Put(GPU_MESH);
	Put(id);
	Put(mesh.vertices.size());
	Put(mesh.indices.size());
	size_t vertexBytes = mesh.vertices.size() * sizeof(D3DRMVERTEX);
	memcpy(PutBytes(vertexBytes), mesh.vertices.data(), vertexBytes);
	size_t indexBytes = mesh.indices.size() * sizeof(uint16_t);
	memcpy(PutBytes(indexBytes), mesh.indices.data(), indexBytes);
}

void Direct3DRMFlashRenderer::AddMeshDestroyCallback(Uint32 id, IDirect3DRMMesh* mesh)
{
	RegisterDestroyCallback(mesh, id, [](Direct3DRMRenderer* renderer, Uint32 meshId) {
		auto& cache = static_cast<Direct3DRMFlashRenderer*>(renderer)->m_meshs[meshId];
		cache.meshGroup = nullptr;
		cache.vertices.clear();
		cache.indices.clear();
		Put(GPU_FREE_MESH);
		Put(meshId);
	});
}

Uint32 Direct3DRMFlashRenderer::GetMeshId(IDirect3DRMMesh* mesh, const MeshGroup* meshGroup)
{
	Uint32 free = m_meshs.size();
	for (Uint32 i = 0; i < m_meshs.size(); ++i) {
		auto& cache = m_meshs[i];
		if (cache.meshGroup == meshGroup) {
			if (cache.version != meshGroup->version) {
				cache = UploadMesh(*meshGroup);
				PutMesh(i, cache);
			}
			return i;
		}
		if (!cache.meshGroup && free == m_meshs.size()) {
			free = i;
		}
	}

	if (free == m_meshs.size()) {
		m_meshs.push_back({});
	}
	m_meshs[free] = UploadMesh(*meshGroup);
	PutMesh(free, m_meshs[free]);
	AddMeshDestroyCallback(free, mesh);
	return free;
}

HRESULT Direct3DRMFlashRenderer::BeginFrame()
{
	Put(GPU_BEGIN_3D);
	return DD_OK;
}

void Direct3DRMFlashRenderer::EnableTransparency()
{
	Put(GPU_BLEND);
}

// The constant registers, in the order the vertex shader expects them.
void Direct3DRMFlashRenderer::SubmitDraw(
	DWORD meshId,
	const D3DRMMATRIX4D& modelViewMatrix,
	const D3DRMMATRIX4D& worldMatrix,
	const D3DRMMATRIX4D& viewMatrix,
	const Matrix3x3& normalMatrix,
	const Appearance& appearance
)
{
	Put(GPU_DRAW);
	Put(meshId);
	Put(appearance.textureId);

	D3DRMMATRIX4D mvp;
	MultiplyMatrix(mvp, modelViewMatrix, m_projection);
	for (int i = 0; i < 4; ++i) {
		PutVector(mvp[0][i], mvp[1][i], mvp[2][i], mvp[3][i]);
	}
	for (int i = 0; i < 3; ++i) {
		PutVector(normalMatrix[0][i], normalMatrix[1][i], normalMatrix[2][i], 0);
	}
	PutVector(
		appearance.color.r / 255.0f,
		appearance.color.g / 255.0f,
		appearance.color.b / 255.0f,
		appearance.color.a / 255.0f
	);

	D3DVECTOR origin = {worldMatrix[3][0], worldMatrix[3][1], worldMatrix[3][2]};
	D3DVECTOR toward[3] = {};
	for (size_t i = 0; i < 3; ++i) {
		if (i >= m_lights.size()) {
			// Any non-zero vector: the shader normalizes it.
			PutVector(0, 1, 0, 0);
			PutVector(0, 0, 0, 0);
			continue;
		}
		const SceneLight& light = m_lights[i];
		// The shader subtracts the vertex position, scaled by w, to get the
		// direction of a point light. Its specular highlight uses the mesh origin.
		if (light.directional == 1.0f) {
			toward[i] = Normalize({-light.direction.x, -light.direction.y, -light.direction.z});
			PutVector(toward[i].x, toward[i].y, toward[i].z, 0);
		}
		else {
			toward[i] = Normalize(
				{light.position.x - origin.x, light.position.y - origin.y, light.position.z - origin.z}
			);
			PutVector(light.position.x, light.position.y, light.position.z, 1);
		}
		PutVector(light.color.r, light.color.g, light.color.b, 0);
	}
	PutVector(m_ambient.r, m_ambient.g, m_ambient.b, 0);

	bool specular = m_lightingModel == D3DLightingModel::DirectX5 && appearance.shininess > 0.0f;
	D3DVECTOR camera = {};
	if (specular) {
		float* c = &camera.x;
		for (int i = 0; i < 3; ++i) {
			c[i] = -(viewMatrix[3][0] * viewMatrix[i][0] + viewMatrix[3][1] * viewMatrix[i][1] +
					 viewMatrix[3][2] * viewMatrix[i][2]);
		}
		camera = Normalize({camera.x - origin.x, camera.y - origin.y, camera.z - origin.z});
	}
	for (int i = 0; i < 3; ++i) {
		D3DVECTOR halfway = {};
		if (specular) {
			halfway = Normalize({camera.x + toward[i].x, camera.y + toward[i].y, camera.z + toward[i].z});
		}
		PutVector(halfway.x, halfway.y, halfway.z, 0);
	}
	PutVector(specular ? appearance.shininess : 1.0f, 0.0f, specular ? 1.0f : 0.0f, 0.0001f);
	for (int i = 0; i < 3; ++i) {
		PutVector(worldMatrix[0][i], worldMatrix[1][i], worldMatrix[2][i], worldMatrix[3][i]);
	}
}

void Direct3DRMFlashRenderer::Resize(int width, int height, const ViewportTransform& viewportTransform)
{
	m_width = m_virtualWidth;
	m_height = m_virtualHeight;
	m_viewportTransform = {1.0f, 0.0f, 0.0f};
}

void Direct3DRMFlashRenderer::Clear(float r, float g, float b)
{
	Put(GPU_CLEAR);
	PutFloat(r);
	PutFloat(g);
	PutFloat(b);
}

void Direct3DRMFlashRenderer::Flip()
{
	Put(GPU_PRESENT);
}

void Direct3DRMFlashRenderer::Draw2DImage(
	Uint32 textureId,
	const SDL_Rect& srcRect,
	const SDL_Rect& dstRect,
	FColor color
)
{
	Put(GPU_IMAGE);
	Put(textureId);
	PutVector(dstRect.x, dstRect.y, dstRect.w, dstRect.h);
	if (textureId == NO_TEXTURE_ID) {
		PutVector(0, 0, 0, 0);
		PutVector(color.r, color.g, color.b, color.a);
		return;
	}
	const Texture& texture = m_textures[textureId];
	float sx = 1.0f / texture.width, sy = 1.0f / texture.height;
	// Padded textures use only part of their area.
	float fx = static_cast<float>(texture.width) / texture.potWidth;
	float fy = static_cast<float>(texture.height) / texture.potHeight;
	PutVector(srcRect.x * sx * fx, srcRect.y * sy * fy, srcRect.w * sx * fx, srcRect.h * sy * fy);
	PutVector(1, 1, 1, 1);
}

// The frame lives on the GPU, so the host is asked for it. The mosaic transition
// reads it to colour its blocks.
extern "C" __attribute__((import_module("env"), import_name("flash_readback"))) void flash_readback(void* pixels);

void Direct3DRMFlashRenderer::Download(SDL_Surface* target, const SDL_Rect& rect)
{
	SDL_Surface* frame = SDL_CreateSurface(640, 480, SDL_PIXELFORMAT_ARGB32);
	if (!frame) {
		return;
	}
	flash_readback(frame->pixels);
	SDL_BlitSurfaceScaled(frame, &rect, target, nullptr, SDL_SCALEMODE_LINEAR);
	SDL_DestroySurface(frame);
}
