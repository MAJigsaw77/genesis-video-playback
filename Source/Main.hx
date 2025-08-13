package;

import cpp.ConstCharStar;
import cpp.Float32;
import cpp.RawPointer;
import cpp.StdVector;
import cpp.VoidStarConstStar;

import genesis.Genesis;
import genesis.GsBackend;
import genesis.GsBuffer;
import genesis.GsClearFlags;
import genesis.GsCommandList;
import genesis.GsConfig;
import genesis.GsPipeline;
import genesis.GsProgram;
import genesis.GsShader;
import genesis.GsTexture;
import genesis.GsUniformLocation;
import genesis.GsVtxLayout;

import haxe.Resource;
import haxe.io.Bytes;
import haxe.io.BytesData;
import haxe.io.Path;

import portal.Portal;
import portal.PtBackend;
import portal.PtConfig;
import portal.PtWindow;

import sys.FileSystem;
import sys.thread.Mutex;

import vlc.LibVLC;
import vlc.Types;

using StringTools;

@:cppNamespaceCode('
static void *video_lock(void *opaque, void **planes)
{
	if (opaque)
	{
		hx::SetTopOfStack((int *)99, true);

		void *picture = reinterpret_cast<Main_obj *>(opaque)->videoLock(planes);

		hx::SetTopOfStack((int *)0, true);

		return picture;
	}

	return nullptr;
}

static void video_unlock(void *opaque, void *picture, void *const *planes)
{
	if (opaque)
	{
		hx::SetTopOfStack((int *)99, true);

		reinterpret_cast<Main_obj *>(opaque)->videoUnlock(planes);

		hx::SetTopOfStack((int *)0, true);
	}
}

static void video_display(void *opaque, void *picture)
{
	if (opaque)
	{
		hx::SetTopOfStack((int *)99, true);

		reinterpret_cast<Main_obj *>(opaque)->videoDisplay(picture);

		hx::SetTopOfStack((int *)0, true);
	}
}
')
class Main
{
	@:noCompletion
	private static var VERTEX_BUFFER_DATA:Array<Float32> = [
		-1.0, -1.0, 0.0, 0.0, 1.0,
		 1.0, -1.0, 0.0, 1.0, 1.0,
		 1.0,  1.0, 0.0, 1.0, 0.0,
		-1.0,  1.0, 0.0, 0.0, 0.0
	];

	@:noCompletion
	private static final INDEX_BUFFER_DATA:Array<Int> = [
		0, 1, 2,
		2, 3, 0
	];

	@:noCompletion
	private static final VIDEO_WIDTH:Int = 1280;

	@:noCompletion
	private static final VIDEO_HEIGHT:Int = 720;

	public static function main():Void
	{
		new Main();
	}

	private var window:PtWindow;
	private var ptConfig:PtConfig;
	private var ptBackend:PtBackend;
	private var backend:GsBackend;
	private var config:GsConfig;
	private var commandList:GsCommandList;
	private var pipeline:GsPipeline;
	private var layout:GsVtxLayout;
	private var program:GsProgram;
	private var vertexShader:GsShader;
	private var fragmentShader:GsShader;
	private var vertexBuffer:GsBuffer;
	private var indexBuffer:GsBuffer;

	private var vlcInstance:RawPointer<LibVLC_Instance_T>;
	private var vlcMediaPlayer:RawPointer<LibVLC_Media_Player_T>;
	private var vlcMedia:RawPointer<LibVLC_Media_T>;

	private var vlcTextureShouldUpdate:Bool = false;
	private var vlcTextureMutex:Mutex = new Mutex();
	private var vlcTextureUniform:GsUniformLocation;
	private var vlcTexturePixels:BytesData = new BytesData();
	private var vlcTexture:GsTexture;

	public function new():Void
	{
		initFramework();
	}

	@:noCompletion
	private function initFramework():Void
	{
		final args:StdVector<ConstCharStar> = new cpp.StdVector<ConstCharStar>();

		args.push_back("--ignore-config");
		args.push_back("--drop-late-frames");
		args.push_back("--intf=none");
		args.push_back("--vout=none");
		args.push_back("--no-interact");
		args.push_back("--no-keyboard-events");
		args.push_back("--no-mouse-events");
		args.push_back("--no-snapshot-preview");
		args.push_back("--no-sub-autodetect-file");
		args.push_back("--no-video-title-show");
		args.push_back("--no-xlib");
		args.push_back("--quiet");

		#if windows
		final pluginPath:String = Path.join([Path.directory(Sys.programPath()), 'plugins']);

		if (FileSystem.exists(Path.join([pluginPath, 'plugins.dat'])))
			args.push_back("--no-plugins-scan");
		else
			args.push_back("--reset-plugins-cache");
		#end

		vlcInstance = LibVLC.alloc(args.size(), args.data());

		ptBackend = Portal.createBackend(Portal.getOptimalBackendType());

		ptConfig = Portal.createConfig();
		ptConfig.backend = ptBackend;
		Portal.init(ptConfig);

		window = Portal.createWindow("Genesis Video Playback", 1280, 720);
		window.useGLContext();

		backend = Genesis.createBackend(Genesis.getOptimalBackendType());

		config = Genesis.createConfig();
		config.backend = backend;
		Genesis.init(config);

		commandList = Genesis.createCommandList();

		#if (emscripten || android)
		vertexShader = Genesis.createShader(GS_SHADER_TYPE_VERTEX, Resource.getString('assets/Shaders/GLES/default.vert'));
		fragmentShader = Genesis.createShader(GS_SHADER_TYPE_FRAGMENT, Resource.getString('assets/Shaders/GLES/default.frag'));
		#else
		vertexShader = Genesis.createShader(GS_SHADER_TYPE_VERTEX, Resource.getString('assets/Shaders/GL/default.vert'));
		fragmentShader = Genesis.createShader(GS_SHADER_TYPE_FRAGMENT, Resource.getString('assets/Shaders/GL/default.frag'));
		#end

		program = Genesis.createProgram();
		program.attachShader(vertexShader);
		program.attachShader(fragmentShader);
		program.build();

		layout = Genesis.createLayout();
		layout.add(0, GS_ATTRIB_TYPE_FLOAT, 3);
		layout.add(1, GS_ATTRIB_TYPE_FLOAT, 2);
		layout.build();

		pipeline = Genesis.createPipeline();
		pipeline.layout = layout;
		pipeline.program = program;
		pipeline.msaa_samples = 4;

		vertexBuffer = Genesis.createBuffer(GS_BUFFER_TYPE_VERTEX, GS_BUFFER_INTENT_DRAW_STATIC);
		vertexBuffer.setData(VERTEX_BUFFER_DATA);

		indexBuffer = Genesis.createBuffer(GS_BUFFER_TYPE_INDEX, GS_BUFFER_INTENT_DRAW_STATIC);
		indexBuffer.setData(INDEX_BUFFER_DATA);

		{
			vlcMediaPlayer = LibVLC.media_player_new(vlcInstance);

			LibVLC.video_set_callbacks(vlcMediaPlayer, untyped __cpp__('video_lock'), untyped __cpp__('video_unlock'), untyped __cpp__('video_display'),
				untyped __cpp__('this'));

			LibVLC.video_set_format(vlcMediaPlayer, "RGBA", VIDEO_WIDTH, VIDEO_HEIGHT, VIDEO_WIDTH * 4);

			vlcMedia = LibVLC.media_new_location(vlcInstance,
				'https://github.com/FunkinCrew/funkin.assets/raw/refs/heads/main/videos/videos/stressCutscene.mp4');

			LibVLC.media_player_set_media(vlcMediaPlayer, vlcMedia);

			{
				vlcTextureMutex.acquire();

				vlcTexturePixels.resize(VIDEO_WIDTH * VIDEO_HEIGHT * 4);

				vlcTexture = Genesis.createTextureSimple(VIDEO_WIDTH, VIDEO_HEIGHT, GS_TEXTURE_FORMAT_RGBA8);
				vlcTexture.setData(Bytes.ofData(vlcTexturePixels));
				vlcTexture.generateMipmaps();

				vlcTextureUniform = program.getUniformLocation('uTexture');

				vlcTextureMutex.release();
			}

			LibVLC.media_player_play(vlcMediaPlayer);
		}

		Genesis.startMainloop(loopFramework);
	}

	@:noCompletion
	private function resizeQuad():Void
	{
		var winW = window.getFramebufferWidth();
		var winH = window.getFramebufferHeight();
		var vidW = VIDEO_WIDTH;
		var vidH = VIDEO_HEIGHT;

		var winAspect = winW / winH;
		var vidAspect = vidW / vidH;

		var scaleX = 1.0;
		var scaleY = 1.0;

		if (winAspect > vidAspect)
		{
			scaleX = vidAspect / winAspect;
		}
		else
		{
			scaleY = winAspect / vidAspect;
		}

		VERTEX_BUFFER_DATA = [
			-scaleX, -scaleY, 0.0, 0.0, 1.0,
			 scaleX, -scaleY, 0.0, 1.0, 1.0,
			 scaleX,  scaleY, 0.0, 1.0, 0.0,
			-scaleX,  scaleY, 0.0, 0.0, 0.0
		];

		vertexBuffer.setData(VERTEX_BUFFER_DATA);
	}

	@:noCompletion
	private function loopFramework():Void
	{
		if (!window.shouldWindowClose())
		{
			if (commandList != null && vlcTexture != null)
			{
				resizeQuad();

				if (vlcTextureShouldUpdate)
				{
					{
						vlcTextureMutex.acquire();

						vlcTexture.setData(Bytes.ofData(vlcTexturePixels));

						vlcTextureMutex.release();
					}

					vlcTextureShouldUpdate = false;
				}

				commandList.begin();
				commandList.setViewport(0, 0, window.getFramebufferWidth(), window.getFramebufferHeight());
				commandList.clear(GS_CLEAR_COLOR | GS_CLEAR_DEPTH);
				commandList.usePipeline(pipeline);
				commandList.setUniformInt(vlcTextureUniform, 0);
				commandList.useBuffer(vertexBuffer);
				commandList.useBuffer(indexBuffer);
				commandList.useTexture(vlcTexture, 0);
				commandList.drawIndexed(6);
				commandList.end();
				commandList.submit();
			}

			Genesis.frame();

			window.swapBuffers();

			window.pollEvents();
		}
		else
		{
			shutdownFramework();
		}
	}

	@:noCompletion
	private function shutdownFramework():Void
	{
		Genesis.stopMainloop();

		{
			commandList.destroy();
			pipeline.destroy();
			layout.destroy();
			vertexBuffer.destroy();
			indexBuffer.destroy();
			vertexShader.destroy();
			fragmentShader.destroy();
			program.destroy();
		}

		Genesis.shutdown();

		{
			backend.destroy();
			config.destroy();
			window.destroy();
		}

		Portal.shutdown();

		if (vlcInstance != null)
		{
			if (LibVLC.media_player_is_playing(vlcMediaPlayer) > 0)
				LibVLC.media_player_stop(vlcMediaPlayer);

			LibVLC.media_release(vlcMedia);
			LibVLC.media_player_release(vlcMediaPlayer);
			LibVLC.release(vlcInstance);
		}
	}

	@:keep
	@:noCompletion
	@:unreflective
	private function videoLock(planes:RawPointer<RawPointer<Void>>):RawPointer<Void>
	{
		vlcTextureMutex.acquire();

		if (vlcTexturePixels != null)
			planes[0] = untyped vlcTexturePixels.getBase();

		return untyped nullptr;
	}

	@:keep
	@:noCompletion
	@:unreflective
	private function videoUnlock(planes:VoidStarConstStar):Void
	{
		vlcTextureMutex.release();
	}

	@:keep
	@:noCompletion
	@:unreflective
	private function videoDisplay(picture:RawPointer<Void>):Void
	{
		vlcTextureShouldUpdate = true;
	}
}
