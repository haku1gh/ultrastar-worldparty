{*
    UltraStar WorldParty - Karaoke Game

	UltraStar WorldParty is the legal property of its developers,
	whose names	are too numerous to list here. Please refer to the
	COPYRIGHT file distributed with this source distribution.

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published by
    the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

    You should have received a copy of the GNU General Public License
    along with this program. Check "LICENSE" file. If not, see
	<http://www.gnu.org/licenses/>.
 *}

unit USongs;

interface

{$MODE OBJFPC}

{$I switches.inc}

uses
  Classes,
  {$IFDEF MSWINDOWS}
    Windows,
    LazUTF8Classes,
  {$ELSE}
    baseunix,
    cthreads,
    cmem,
    {$IFNDEF DARWIN}
    syscall,
    {$ENDIF}
    UnixType,
  {$ENDIF}
  CpuCount,
  sdl2,
  SysUtils,
  UCatCovers,
  UCommon,
  UImage,
  UIni,
  ULog,
  UPath,
  UPlatform,
  UPlaylist,
  USong,
  UTexture;

type
  TSongFilter = (sfAll, sfArtist, sfCategory, sfPlaylist, sfTitle);

  TScore = record
    Name:   UTF8String;
    Score:  integer;
    Length: string;
  end;

  TProgressSong = record
    Folder: UTF8String;
    FolderProcessed: UTF8String;
    Total: integer;
    Finished: boolean;
    CoversPreload: boolean;
  end;

  TSongsParse = class(TThread)
    private
      Event: PRTLEvent; //event to fire parsing songs
      TxtParsed: integer; //number of txts parsed
      TxtsParsed: TList; //list to store all parsed songs as TSong object
      Txts: TList; //list to store only correct songs from TxtsParsed
    protected
      procedure Execute; override;
    public
      constructor Create();
      destructor Destroy(); override;
      procedure Stop(); //wakes up and ends the thread
      procedure AddSong(const TxtFile: IPath);
      function GetTxtParsed(): integer;
      function GetTxts(): TList;
  end;

  TSongs = class(TThread)
    private
      Event: PRTLEvent; //event to fire cover preload
      PreloadCover: boolean;
      ProgressSong: TProgressSong;
      Threads: array of TSongsParse; //threads to parse songs
      Thread: integer; //current thread
      CoresAvailable: integer; //cores available for working threads
      ForceScan: boolean; //true = search the song directories (songs of unchanged txt files are taken from the database)
      FullParse: boolean; //true = parse all txt files, even the unchanged ones
      KnownStamps: TStringList; //songs of the database (key = txt file, sorted), only during ScanDirs
      ParsedStamps: TStringList; //new or changed txt files which are parsed (key = txt file), only during ScanDirs
      ReusedSongs: TList; //songs which are taken from the database, only during ScanDirs
      ParseCount: integer; //number of txt files sent to the parser threads
      ReusedCount: integer; //the first ReusedCount songs of SongList are taken from the database (only for the log)
      procedure FindTxts(const Dir: IPath);
      function CacheFileName(): UTF8String;
      function LoadFromCache(): boolean;
      procedure SaveToCache(Stamps: TStringList);
      procedure LoadKnownSongs();
      procedure FreeSongs();
      procedure ScanDirs();
      procedure CreateCoverDB();
      function CoverDBComplete(): boolean;
      procedure WarmUpCoverDB();
    protected
      procedure Execute; override;
    public
      SongList: TList; //array of songs
      Selected: integer; //selected song index
      constructor Create(AForceScan: boolean = false; AFullParse: boolean = false);
      destructor Destroy(); override;
      function GetLoadProgress(): TProgressSong;
      function LoadCoverTexture(Song: TSong): TTexture; //cover texture from the cover database (or from the file if it is not in the database)
      procedure PreloadCovers(Preload: boolean);
      procedure Sort(OrderType: TSortingType);
  end;

  TCatSongs = class
    private
      ShowDuets: boolean;
      ShowCategories: boolean;
      Sorting: integer;
      VisibleSongs: integer;
      CategoryList: TList; //category entries created by Refresh (owned by this object)
      procedure SortSongs();
      procedure FreeCategories();
    public
      Song: array of TSong; //songs categorized
      Selected: integer; //selected song index
      CatNumShow: integer; //selected category (-1 = all songs/all categories, -3 = playlist)
      CatCount: integer; //number of categories
      constructor Create();
      destructor Destroy(); override;
      function FindGlobalIndex(VisibleIndex:integer): integer; //find global index of all songs from a index of visible songs subgroup
      function FindVisibleIndex(Index: integer): integer; //find the index of a song in the subset of all visible songs
      function GetVisibleSongs(): integer; //returns number of visible songs
      function IsFilterApplied(): boolean; //returns if some filter has been applied to song list
      function Refresh(Sort: integer; Categories: boolean; Duets: boolean): boolean; //sets sorting, show or not songs in categories and/or duets refreshing songs array
      function SetFilter(FilterStr: UTF8String; Filter: TSongFilter = sfAll): cardinal;
      function ShowCategory(Index: integer): integer; //show songs of a category
      procedure ShowPlaylist(Index: integer); //show songs of a playlist
  end;

var
  Songs: TSongs; //all songs
  CatSongs: TCatSongs; //categorized songs

implementation

uses
  FileUtil,
  Math,
  StrUtils,
  UFiles,
  UFilesystem,
  UGraphic,
  ULanguage,
  UMain,
  UNote,
  SQLiteTable3,
  UPathUtils,
  UTextEncoding,
  UUnicodeUtils;

type
  PProgressSong = ^TProgressSong;

{ ", about 1:30 min left" if the remaining time can be estimated (empty text otherwise) }
function RemainingText(Done, Total: integer; StartTick: QWord): string;
var
  Elapsed, Secs: QWord;
begin
  Result := '';
  if (Done < 20) or (Total <= Done) then
    Exit;
  Elapsed := GetTickCount64() - StartTick;
  if Elapsed < 3000 then //too early for an estimate
    Exit;
  Secs := (Elapsed * QWord(Total - Done) div QWord(Done)) div 1000;
  Result := Format(', about %d:%.2d min left', [Integer(Secs div 60), Integer(Secs mod 60)]);
end;

type
  { modification time and size of a txt file: if both are unchanged the song is taken from the database }
  TFileStamp = class
    Time: integer;
    Size: int64;
    Song: TSong; //song from the database (nil for songs which have to be parsed)
    Used: boolean; //the song from the database was taken over
  end;

const
  SONG_CACHE_VERSION = 2; // increase if the table layout or the TSong fields change

type
  TSongCache = class
    private
      DB: TSQLiteDatabase;
      function GetMeta(const Key: UTF8String): UTF8String;
      procedure SetMeta(const Key, Value: UTF8String);
      function SongDirsSignature(): UTF8String;
    public
      constructor Create(const FileName: UTF8String);
      destructor Destroy(); override;
      // true if the cache was written with this version and for the same song directories
      function IsValid(): boolean;
      // appends TSong objects to List (owner of the objects is the caller!).
      // If Stamps is given, a TFileStamp is added for every song (key = txt file)
      function Load(List: TList; Stamps: TStringList = nil; Progress: PProgressSong = nil): boolean;
      // replaces the whole cache content with the songs of List.
      // Stamps (sorted, key = txt file) gives the file time and size of the songs
      procedure Save(List: TList; Stamps: TStringList = nil);
  end;

const
  cSongs = 'us_songcache';
  cMeta  = 'us_songcache_meta';

function PathToStr(const P: IPath): UTF8String;
begin
  if P.IsUnset() then
    Result := ''
  else
    Result := P.ToUTF8();
end;

function StrToPath(const S: UTF8String): IPath;
begin
  if S = '' then
    Result := PATH_NONE()
  else
    Result := UPath.Path(S);
end;

constructor TSongCache.Create(const FileName: UTF8String);
begin
  inherited Create();
  Self.DB := TSQLiteDatabase.Create(FileName);

  Self.DB.ExecSQL('CREATE TABLE IF NOT EXISTS [' + cMeta + '] (' +
                    '[Key] TEXT PRIMARY KEY, ' +
                    '[Value] TEXT NULL' +
                  ');');

  if Self.GetMeta('version') <> IntToStr(SONG_CACHE_VERSION) then
    Self.DB.ExecSQL('DROP TABLE IF EXISTS [' + cSongs + ']'); //table layout of an older version

  Self.DB.ExecSQL('CREATE TABLE IF NOT EXISTS [' + cSongs + '] (' +
                    '[TxtFile] TEXT NOT NULL, ' +
                    '[Title] TEXT NULL, ' +
                    '[Artist] TEXT NULL, ' +
                    '[TitleNoAccent] TEXT NULL, ' +
                    '[ArtistNoAccent] TEXT NULL, ' +
                    '[Genre] TEXT NULL, ' +
                    '[Edition] TEXT NULL, ' +
                    '[Language] TEXT NULL, ' +
                    '[Year] INTEGER NULL, ' +
                    '[Creator] TEXT NULL, ' +
                    '[Fixer] TEXT NULL, ' +
                    '[Mp3] TEXT NULL, ' +
                    '[Cover] TEXT NULL, ' +
                    '[Background] TEXT NULL, ' +
                    '[Video] TEXT NULL, ' +
                    '[VideoGAP] REAL NULL, ' +
                    '[StartSec] REAL NULL, ' +
                    '[Finish] INTEGER NULL, ' +
                    '[BPM] REAL NULL, ' +
                    '[GAP] REAL NULL, ' +
                    '[Encoding] INTEGER NULL, ' +
                    '[PreviewStart] REAL NULL, ' +
                    '[MedleySource] INTEGER NULL, ' +
                    '[MedleyStart] INTEGER NULL, ' +
                    '[MedleyEnd] INTEGER NULL, ' +
                    '[IsDuet] INTEGER NULL, ' +
                    '[HasRap] INTEGER NULL, ' +
                    '[DuetName1] TEXT NULL, ' +
                    '[DuetName2] TEXT NULL, ' +
                    '[MD5] TEXT NULL, ' +
                    '[FileTime] INTEGER NULL, ' +
                    '[FileSize] INTEGER NULL' +
                  ');');
end;

destructor TSongCache.Destroy();
begin
  Self.DB.Free();
  inherited;
end;

function TSongCache.GetMeta(const Key: UTF8String): UTF8String;
begin
  Result := Self.DB.GetTableString('SELECT [Value] FROM [' + cMeta + '] WHERE [Key] = ?', [Key]);
end;

procedure TSongCache.SetMeta(const Key, Value: UTF8String);
begin
  Self.DB.ExecSQL('INSERT OR REPLACE INTO [' + cMeta + '] ([Key], [Value]) VALUES (?, ?)', [Key, Value]);
end;

{ All configured song directories as one string. If the user changes the
  directories in the ini file the cache is not valid anymore. }
function TSongCache.SongDirsSignature(): UTF8String;
var
  I: integer;
begin
  Result := '';
  for I := 0 to UPathUtils.SongPaths.Count - 1 do
    Result := Result + IPath(UPathUtils.SongPaths[I]).ToUTF8() + '|';
end;

function TSongCache.IsValid(): boolean;
begin
  Result := (Self.GetMeta('version') = IntToStr(SONG_CACHE_VERSION)) and
            (Self.GetMeta('songdirs') = Self.SongDirsSignature());
end;

function TSongCache.Load(List: TList; Stamps: TStringList = nil; Progress: PProgressSong = nil): boolean;
var
  Table: TSQLiteUniTable;
  Song: TSong;
  Stamp: TFileStamp;
  Expected, Count: integer;
  StartTick: QWord;
begin
  Result := false;
  if not Self.IsValid() then
    Exit;
  Expected := StrToIntDef(Self.DB.GetTableString('SELECT COUNT(*) FROM [' + cSongs + ']'), 0);
  Count := 0;
  StartTick := GetTickCount64();

  Table := Self.DB.GetUniTable(
    'SELECT [TxtFile], [Title], [Artist], [TitleNoAccent], [ArtistNoAccent], ' +      // 0..4
           '[Genre], [Edition], [Language], [Year], [Creator], [Fixer], ' +           // 5..10
           '[Mp3], [Cover], [Background], [Video], ' +                                // 11..14
           '[VideoGAP], [StartSec], [Finish], [BPM], [GAP], ' +                       // 15..19
           '[Encoding], [PreviewStart], [MedleySource], [MedleyStart], [MedleyEnd], ' + // 20..24
           '[IsDuet], [HasRap], [DuetName1], [DuetName2], [MD5], ' +                  // 25..29
           '[FileTime], [FileSize] ' +                                                // 30..31
    'FROM [' + cSongs + ']');
  try
    while not Table.EOF do
    begin
      // sets Path, FileName, FullPath and Folder (category) from the txt filename
      Song := TSong.Create(UPath.Path(Table.FieldAsString(0)));
      List.Add(Song);

      Inc(Count);
      if Assigned(Progress) and ((Count mod 200) = 0) then
      begin
        Progress^.Total := Count;
        Progress^.FolderProcessed := IntToStr(Count) + ' / ' + IntToStr(Expected) + RemainingText(Count, Expected, StartTick);
      end;

      if Assigned(Stamps) then
      begin
        Stamp := TFileStamp.Create();
        Stamp.Time := Integer(Table.FieldAsInteger(30));
        Stamp.Size := Table.FieldAsInteger(31);
        Stamp.Song := Song;
        Stamps.AddObject(Table.FieldAsString(0), Stamp);
      end;

      Song.Title          := Table.FieldAsString(1);
      Song.Artist         := Table.FieldAsString(2);
      Song.TitleNoAccent  := Table.FieldAsString(3);
      Song.ArtistNoAccent := Table.FieldAsString(4);
      Song.Genre          := Table.FieldAsString(5);
      Song.Edition        := Table.FieldAsString(6);
      Song.Language       := Table.FieldAsString(7);
      Song.Year           := Integer(Table.FieldAsInteger(8));
      Song.Creator        := Table.FieldAsString(9);
      Song.Fixer          := Table.FieldAsString(10);
      Song.Mp3            := StrToPath(Table.FieldAsString(11));
      Song.Cover          := StrToPath(Table.FieldAsString(12));
      Song.Background     := StrToPath(Table.FieldAsString(13));
      Song.Video          := StrToPath(Table.FieldAsString(14));
      Song.VideoGAP       := Table.FieldAsDouble(15);
      Song.Start          := Table.FieldAsDouble(16);
      Song.Finish         := Integer(Table.FieldAsInteger(17));
      Song.BPM            := Table.FieldAsDouble(18);
      Song.GAP            := Table.FieldAsDouble(19);
      Song.Encoding       := TEncoding(Integer(Table.FieldAsInteger(20)));
      Song.PreviewStart   := Table.FieldAsDouble(21);
      Song.Medley.Source    := TMedleySource(Integer(Table.FieldAsInteger(22)));
      Song.Medley.StartBeat := Integer(Table.FieldAsInteger(23));
      Song.Medley.EndBeat   := Integer(Table.FieldAsInteger(24));
      Song.isDuet         := Table.FieldAsInteger(25) <> 0;
      Song.hasRap         := Table.FieldAsInteger(26) <> 0;
      Song.DuetNames[0]   := Table.FieldAsString(27);
      Song.DuetNames[1]   := Table.FieldAsString(28);
      Song.MD5            := Table.FieldAsString(29);
      Song.Validated      := true;

      Table.Next();
    end;
  finally
    Table.Free();
  end;

  Result := List.Count > 0;
end;

procedure TSongCache.Save(List: TList; Stamps: TStringList = nil);
var
  I, Idx, FTime: integer;
  FSize: int64;
  Key: UTF8String;
  Song: TSong;
begin
  Self.DB.BeginTransaction();
  try
    Self.DB.ExecSQL('DELETE FROM [' + cSongs + ']');

    for I := 0 to List.Count - 1 do
    begin
      Song := TSong(List[I]);
      Key := PathToStr(Song.Path.Append(Song.FileName));
      FTime := 0;
      FSize := 0;
      if Assigned(Stamps) and Stamps.Find(Key, Idx) then
      begin
        FTime := TFileStamp(Stamps.Objects[Idx]).Time;
        FSize := TFileStamp(Stamps.Objects[Idx]).Size;
      end;
      Self.DB.ExecSQL(
        'INSERT INTO [' + cSongs + '] (' +
          '[TxtFile], [Title], [Artist], [TitleNoAccent], [ArtistNoAccent], ' +
          '[Genre], [Edition], [Language], [Year], [Creator], [Fixer], ' +
          '[Mp3], [Cover], [Background], [Video], ' +
          '[VideoGAP], [StartSec], [Finish], [BPM], [GAP], ' +
          '[Encoding], [PreviewStart], [MedleySource], [MedleyStart], [MedleyEnd], ' +
          '[IsDuet], [HasRap], [DuetName1], [DuetName2], [MD5], [FileTime], [FileSize]) ' +
        'VALUES (?,?,?,?,?, ?,?,?,?,?,?, ?,?,?,?, ?,?,?,?,?, ?,?,?,?,?, ?,?,?,?,?, ?,?)',
        [
          Key,
          Song.Title, Song.Artist, Song.TitleNoAccent, Song.ArtistNoAccent,
          Song.Genre, Song.Edition, Song.Language, Song.Year, Song.Creator, Song.Fixer,
          PathToStr(Song.Mp3), PathToStr(Song.Cover), PathToStr(Song.Background), PathToStr(Song.Video),
          Song.VideoGAP, Song.Start, Song.Finish, Song.BPM, Song.GAP,
          Ord(Song.Encoding), Song.PreviewStart, Ord(Song.Medley.Source), Song.Medley.StartBeat, Song.Medley.EndBeat,
          Song.isDuet, Song.hasRap, Song.DuetNames[0], Song.DuetNames[1], Song.MD5,
          FTime, FSize
        ]);
    end;

    Self.SetMeta('version', IntToStr(SONG_CACHE_VERSION));
    Self.SetMeta('songdirs', Self.SongDirsSignature());
    Self.DB.Commit();
  except
    Self.DB.Rollback();
    raise;
  end;

  // SQLite does not give free space back to the file system after DELETE,
  // so shrink the file (must be outside of a transaction)
  try
    Self.DB.ExecSQL('VACUUM');
  except
    on E: Exception do
      ; // not critical, the file is only bigger than needed
  end;
end;


const
  cCoverTable = 'us_covercache'; //the JPEGs
  cCoverFiles = 'us_covercache_files'; //time and size of the cover files (small table, so it is read fast)
  cCoverMeta = 'us_covercache_meta';
  cCoverVersion = '2'; //changes if the table layout changes
  CoverSize = 256; //covers are stored as CoverSize x CoverSize pixel JPEG
  CoverQuality = 75; //JPEG quality

type
  TCoverCache = class
    private
      DB: TSQLiteDatabase;
      function GetMeta(const Key: UTF8String): UTF8String;
    public
      constructor Create(const FileName: UTF8String);
      destructor Destroy(); override;
      procedure BeginBatch();
      procedure EndBatch();
      procedure Add(const CoverFile: UTF8String; Data: TMemoryStream; FileTime: integer; FileSize: int64);
      function LoadTexture(const CoverFile: IPath): TTexture;
      procedure Delete(const CoverFile: UTF8String);
      procedure GetFileStamps(List: TStringList); //key = cover file, TFileStamp objects (owned by the list, if OwnsObjects is set)
      procedure SetMeta(const Key, Value: UTF8String);
      function IsComplete(): boolean; //false if the last update was interrupted
      procedure Shrink(); //gives free space back to the file system if it is worthwhile
  end;

var
  CoverReadDB: TCoverCache = nil; //connection used by the main thread to read the covers

{ Time and size of a file, in the same form as the directory search returns them.
  False if the file does not exist. }
function GetFileStamp(const FileName: IPath; out FileTime: integer; out FileSize: int64): boolean;
var
  Iter: IFileIterator;
  Info: TFileInfo;
begin
  Result := false;
  FileTime := 0;
  FileSize := 0;
  Iter := FileSystem.FileFind(FileName, faAnyFile);
  if Iter.HasNext() then
  begin
    Info := Iter.Next();
    FileTime := Info.Time;
    FileSize := Info.Size;
    Result := true;
  end;
end;

constructor TCoverCache.Create(const FileName: UTF8String);
begin
  inherited Create();
  Self.DB := TSQLiteDatabase.Create(FileName);
  Self.DB.ExecSQL('CREATE TABLE IF NOT EXISTS [' + cCoverMeta + '] (' +
                    '[Key] TEXT PRIMARY KEY, ' +
                    '[Value] TEXT NULL' +
                  ');');
  if Self.GetMeta('version') <> cCoverVersion then
  begin
    //new database or table layout of an older version: start empty, everything has to be created again
    Self.DB.ExecSQL('DROP TABLE IF EXISTS [' + cCoverTable + ']');
    Self.DB.ExecSQL('DROP TABLE IF EXISTS [' + cCoverFiles + ']');
    Self.SetMeta('complete', '0');
    Self.SetMeta('version', cCoverVersion);
  end;
  Self.DB.ExecSQL('CREATE TABLE IF NOT EXISTS [' + cCoverTable + '] (' +
                    '[CoverFile] TEXT PRIMARY KEY, ' +
                    '[Data] BLOB NOT NULL' +
                  ');');
  Self.DB.ExecSQL('CREATE TABLE IF NOT EXISTS [' + cCoverFiles + '] (' +
                    '[CoverFile] TEXT PRIMARY KEY, ' +
                    '[FileTime] INTEGER NULL, ' +
                    '[FileSize] INTEGER NULL' +
                  ');');
end;

destructor TCoverCache.Destroy();
begin
  Self.DB.Free();
  inherited;
end;

function TCoverCache.GetMeta(const Key: UTF8String): UTF8String;
begin
  Result := Self.DB.GetTableString('SELECT [Value] FROM [' + cCoverMeta + '] WHERE [Key] = ?', [Key]);
end;

procedure TCoverCache.SetMeta(const Key, Value: UTF8String);
begin
  Self.DB.ExecSQL('INSERT OR REPLACE INTO [' + cCoverMeta + '] ([Key], [Value]) VALUES (?, ?)', [Key, Value]);
end;

function TCoverCache.IsComplete(): boolean;
begin
  Result := Self.GetMeta('complete') = '1';
end;

procedure TCoverCache.BeginBatch();
begin
  Self.DB.BeginTransaction();
end;

procedure TCoverCache.EndBatch();
begin
  Self.DB.Commit();
end;

procedure TCoverCache.Add(const CoverFile: UTF8String; Data: TMemoryStream; FileTime: integer; FileSize: int64);
begin
  Self.DB.ExecSQL('INSERT OR REPLACE INTO [' + cCoverTable + '] ([CoverFile], [Data]) VALUES (?, ?)', [CoverFile, Data]);
  Self.DB.ExecSQL('INSERT OR REPLACE INTO [' + cCoverFiles + '] ([CoverFile], [FileTime], [FileSize]) VALUES (?, ?, ?)', [CoverFile, FileTime, FileSize]);
end;

procedure TCoverCache.Delete(const CoverFile: UTF8String);
begin
  Self.DB.ExecSQL('DELETE FROM [' + cCoverTable + '] WHERE [CoverFile] = ?', [CoverFile]);
  Self.DB.ExecSQL('DELETE FROM [' + cCoverFiles + '] WHERE [CoverFile] = ?', [CoverFile]);
end;

procedure TCoverCache.GetFileStamps(List: TStringList);
var
  Table: TSQLiteUniTable;
  Stamp: TFileStamp;
begin
  Table := Self.DB.GetUniTable('SELECT [CoverFile], [FileTime], [FileSize] FROM [' + cCoverFiles + ']');
  try
    while not Table.EOF do
    begin
      Stamp := TFileStamp.Create();
      Stamp.Time := Integer(Table.FieldAsInteger(1));
      Stamp.Size := Table.FieldAsInteger(2);
      List.AddObject(Table.FieldAsString(0), Stamp);
      Table.Next();
    end;
  finally
    Table.Free();
  end;
end;

{ SQLite does not give free space back to the file system after DELETE, so the file is
  rewritten (VACUUM) if more than a quarter of it is unused. Not inside a transaction! }
procedure TCoverCache.Shrink();
var
  FreePages, TotalPages: integer;
begin
  try
    FreePages := StrToIntDef(Self.DB.GetTableString('PRAGMA freelist_count'), 0);
    TotalPages := StrToIntDef(Self.DB.GetTableString('PRAGMA page_count'), 0);
    if (TotalPages > 0) and (FreePages * 4 > TotalPages) then
      Self.DB.ExecSQL('VACUUM');
  except
    on E: Exception do
      ; // not critical, the file is only bigger than needed
  end;
end;

{ Creates the texture of a cover. Result.TexNum is 0 if the cover is not in the database. }
function TCoverCache.LoadTexture(const CoverFile: IPath): TTexture;
var
  Table: TSQLiteUniTable;
  Key: UTF8String;
  Data: Pointer;
  Size: integer;
begin
  Result := Default(TTexture);
  Key := CoverFile.ToUTF8();
  Table := Self.DB.GetUniTable('SELECT [Data] FROM [' + cCoverTable + '] WHERE [CoverFile] = ?', [Key]);
  try
    if not Table.EOF then
    begin
      Data := Table.FieldAsBlobPtr(0, Size);
      Result := UTexture.Texture.LoadTextureFromMemory(Data, Size, CoverFile);
    end;
  finally
    Table.Free();
  end;
end;

const
  CoverThreadsMax = 6; //at most this many threads create covers (every thread holds the decoded image in memory)
  CoverMaxQueue = 64; //finished covers waiting for the database writer, limits the memory used

{ Scales the RGB24 surface Src to the RGB24 surface Dst by averaging the covered source pixels.
  Dst is filled upside down because WriteJPGImage expects bottom-up images (it was written for screenshots). }
procedure ScaleCoverRGB(Src, Dst: PSDL_Surface);
var
  DX, DY, SX, SY, SX0, SX1, SY0, SY1: integer;
  Count, SumR, SumG, SumB: cardinal;
  P, Q: PByte;
begin
  for DY := 0 to Dst^.h - 1 do
  begin
    SY0 := (DY * Src^.h) div Dst^.h;
    SY1 := ((DY + 1) * Src^.h + Dst^.h - 1) div Dst^.h;
    if SY1 <= SY0 then
      SY1 := SY0 + 1;
    if SY1 > Src^.h then
      SY1 := Src^.h;
    Q := PByte(PtrUInt(Dst^.pixels) + PtrUInt((Dst^.h - 1 - DY) * Dst^.pitch));
    for DX := 0 to Dst^.w - 1 do
    begin
      SX0 := (DX * Src^.w) div Dst^.w;
      SX1 := ((DX + 1) * Src^.w + Dst^.w - 1) div Dst^.w;
      if SX1 <= SX0 then
        SX1 := SX0 + 1;
      if SX1 > Src^.w then
        SX1 := Src^.w;
      SumR := 0;
      SumG := 0;
      SumB := 0;
      for SY := SY0 to SY1 - 1 do
      begin
        P := PByte(PtrUInt(Src^.pixels) + PtrUInt(SY * Src^.pitch + SX0 * 3));
        for SX := SX0 to SX1 - 1 do
        begin
          Inc(SumR, P^);
          Inc(P);
          Inc(SumG, P^);
          Inc(P);
          Inc(SumB, P^);
          Inc(P);
        end;
      end;
      Count := cardinal((SY1 - SY0) * (SX1 - SX0));
      Q^ := Byte(SumR div Count);
      Inc(Q);
      Q^ := Byte(SumG div Count);
      Inc(Q);
      Q^ := Byte(SumB div Count);
      Inc(Q);
    end;
  end;
end;

{ Loads a cover file and returns it as a CoverSize x CoverSize JPEG (nil if the file cannot be loaded).
  The JPEG is created in memory, no temporary file is needed. }
function EncodeCover(const CoverPath: IPath): TMemoryStream;
var
  Src, Rgb, Dst: PSDL_Surface;
begin
  Result := nil;
  Src := UImage.LoadImage(CoverPath);
  if not Assigned(Src) then
    Exit;
  Rgb := SDL_ConvertSurfaceFormat(Src, SDL_PIXELFORMAT_RGB24, 0);
  SDL_FreeSurface(Src);
  if not Assigned(Rgb) then
    Exit;
  Dst := SDL_CreateRGBSurface(SDL_SWSURFACE, CoverSize, CoverSize, 24, $0000FF, $00FF00, $FF0000, 0);
  if not Assigned(Dst) then
  begin
    SDL_FreeSurface(Rgb);
    Exit;
  end;
  ScaleCoverRGB(Rgb, Dst);
  SDL_FreeSurface(Rgb);

  Result := TMemoryStream.Create();
  try
    try
      if UImage.WriteJPGImageToStream(Result, Dst, CoverQuality) then
        Result.Position := 0
      else
        FreeAndNil(Result);
    except
      FreeAndNil(Result);
      raise;
    end;
  finally
    SDL_FreeSurface(Dst);
  end;
end;

type
  { a cover which has to be created }
  TCoverJob = class
    Key: UTF8String;
    CoverPath: IPath;
    Time: integer; //time and size of the cover file
    Size: int64;
  end;

  { a finished cover which waits until the songs thread writes it into the database }
  TCoverItem = class
    Key: UTF8String;
    Data: TMemoryStream;
    Time: integer;
    Size: int64;
  end;

  { work shared by the encoder threads and the songs thread }
  TCoverWork = class
    public
      Jobs: TList; //TCoverJob objects, only read
      NextIndex: longint; //next job to process, counted with InterLockedIncrement
      Done: longint; //number of processed jobs
      Active: longint; //number of running encoder threads
      Abort: boolean;
      Items: TList; //finished covers (TCoverItem)
      Lock: TRTLCriticalSection;
      constructor Create(AJobs: TList);
      destructor Destroy(); override;
      procedure Push(Item: TCoverItem);
      function Pop(): TCoverItem;
      function QueueLength(): integer;
  end;

  TCoverEncoder = class(TThread)
    private
      Work: TCoverWork;
    protected
      procedure Execute(); override;
    public
      constructor Create(AWork: TCoverWork);
  end;

constructor TCoverWork.Create(AJobs: TList);
begin
  inherited Create();
  Self.Jobs := AJobs;
  Self.Items := TList.Create();
  InitCriticalSection(Self.Lock);
end;

destructor TCoverWork.Destroy();
var
  I: integer;
begin
  for I := 0 to Self.Items.Count - 1 do //results which were not written (abort)
  begin
    TCoverItem(Self.Items[I]).Data.Free();
    TCoverItem(Self.Items[I]).Free();
  end;
  Self.Items.Free();
  DoneCriticalSection(Self.Lock);
  inherited;
end;

procedure TCoverWork.Push(Item: TCoverItem);
begin
  EnterCriticalSection(Self.Lock);
  try
    Self.Items.Add(Item);
  finally
    LeaveCriticalSection(Self.Lock);
  end;
end;

function TCoverWork.Pop(): TCoverItem;
begin
  Result := nil;
  EnterCriticalSection(Self.Lock);
  try
    if Self.Items.Count > 0 then
    begin
      Result := TCoverItem(Self.Items[0]);
      Self.Items.Delete(0);
    end;
  finally
    LeaveCriticalSection(Self.Lock);
  end;
end;

function TCoverWork.QueueLength(): integer;
begin
  EnterCriticalSection(Self.Lock);
  try
    Result := Self.Items.Count;
  finally
    LeaveCriticalSection(Self.Lock);
  end;
end;

constructor TCoverEncoder.Create(AWork: TCoverWork);
begin
  inherited Create(true); //suspended: the fields must exist before the thread runs
  Self.FreeOnTerminate := true;
  Self.Work := AWork;
  Self.Start();
end;

procedure TCoverEncoder.Execute();
var
  I: longint;
  Job: TCoverJob;
  Data: TMemoryStream;
  Item: TCoverItem;
begin
  try
    while not (Self.Terminated or Self.Work.Abort) do
    begin
      I := InterLockedIncrement(Self.Work.NextIndex) - 1; //every thread takes the next job
      if I >= Self.Work.Jobs.Count then
        Break;
      Job := TCoverJob(Self.Work.Jobs[I]);
      Data := EncodeCover(Job.CoverPath);
      if Assigned(Data) then
      begin
        //the songs thread writes slower than the covers are created: do not collect too many
        while (Self.Work.QueueLength() > CoverMaxQueue) and not (Self.Terminated or Self.Work.Abort) do
          Sleep(5);
        if Self.Terminated or Self.Work.Abort then
          Data.Free()
        else
        begin
          Item := TCoverItem.Create();
          Item.Key := Job.Key;
          Item.Time := Job.Time;
          Item.Size := Job.Size;
          Item.Data := Data;
          Self.Work.Push(Item);
        end;
      end;
      InterLockedIncrement(Self.Work.Done);
    end;
  except
    on E: Exception do
      Log.LogError('Cover thread: ' + E.Message, 'TCoverEncoder.Execute');
  end;
  InterLockedDecrement(Self.Work.Active); //the last access to Work
end;

constructor TSongsParse.Create();
begin
  inherited Create(true); //suspended: the thread must not run before the fields exist
  Self.Event := RTLEventCreate();
  Self.FreeOnTerminate := true;
  Self.TxtParsed := 0;
  Self.Txts := TList.Create();
  Self.TxtsParsed := TList.Create();
  Self.Start();
end;

destructor TSongsParse.Destroy();
begin
  RTLeventDestroy(Self.Event);
  Self.Txts.Free();
  Self.TxtsParsed.Free();
  inherited;
end;

procedure TSongsParse.Stop();
begin
  Self.Terminate();
  RtlEventSetEvent(Self.Event); //otherwise the thread sleeps forever in RtlEventWaitFor
end;

procedure TSongsParse.Execute();
var
  Song: TSong;
  I: integer;
begin
  while not Self.Terminated do
  begin
    RtlEventWaitFor(Self.Event);
    for I := Self.TxtParsed to Self.TxtsParsed.Count - 1 do //start to parse from the last position
    begin
      Song := TSong(Self.TxtsParsed.Items[I]);
      if Song.Analyse() then
        Self.Txts.Add(Song);

      Inc(Self.TxtParsed);
    end;
  end;
end;

procedure TSongsParse.AddSong(const TxtFile: IPath);
begin
  Self.TxtsParsed.Add(USong.TSong.Create(TxtFile));
  RtlEventSetEvent(Self.Event);
end;

function TSongsParse.GetTxtParsed(): integer;
begin
  Result := Self.TxtParsed;
end;

function TSongsParse.GetTxts(): TList;
begin
  Result := Self.Txts;
end;

constructor TSongs.Create(AForceScan: boolean = false; AFullParse: boolean = false);
begin
  inherited Create(true); //suspended: the thread must not run before the fields exist
  Self.Event := RTLEventCreate();
  Self.FreeOnTerminate := false;
  Self.ForceScan := AForceScan;
  Self.FullParse := AFullParse;
  Self.SongList := TList.Create();
  Self.Thread := 0;
  Self.CoresAvailable := Max(0, CpuCount.GetLogicalCpuCount() - 2); //total core - main and songs threads
  Self.Start();
end;

destructor TSongs.Destroy();
begin
  Self.Terminate(); //stops a running cover preload
  RtlEventSetEvent(Self.Event);
  inherited; //waits for the thread
  RTLeventDestroy(Self.Event);
  FreeAndNil(CoverReadDB); //the cover database is replaced by a new TSongs when the songs are reloaded
  Self.FreeSongs(); //nobody uses the songs anymore (CatSongs is freed first)
  Self.SongList.Free();
end;

{ Search for all files and directories }
procedure TSongs.FindTxts(const Dir: IPath);
var
  FileInfo: TFileInfo;
  Iter: IFileIterator;
  TxtFile: IPath;
  Key: UTF8String;
  Idx: integer;
  Stamp, NewStamp: TFileStamp;
begin
  Iter := FileSystem.FileFind(Dir.Append('*'), faAnyFile);
  while Iter.HasNext do //content of current folder
  begin
    FileInfo := Iter.Next; //get file info
    if ((FileInfo.Attr and faDirectory) <> 0) and (not (FileInfo.Name.ToUTF8()[1] = '.')) then //if is a directory try to find more
    begin
      Self.ProgressSong.FolderProcessed := FileInfo.Name.ToNative() + '\n' + IntToStr(Self.ReusedSongs.Count) + ' unchanged, ' + IntToStr(Self.ParseCount) + ' new or changed';
      Self.FindTxts(Dir.Append(FileInfo.Name))
    end
    else if FileInfo.Name.GetExtension().ToNative() = '.txt' then //if is a txt file send to a thread to parse it
    begin
      Inc(Self.ProgressSong.Total);
      TxtFile := Dir.Append(FileInfo.Name);
      Key := TxtFile.GetPath().Append(TxtFile.GetName()).ToUTF8(); //same form as in TSongCache.Save

      //unchanged txt file (same time and size) -> take the song from the database
      Stamp := nil;
      if Assigned(Self.KnownStamps) and Self.KnownStamps.Find(Key, Idx) then
        Stamp := TFileStamp(Self.KnownStamps.Objects[Idx]);

      if Assigned(Stamp) and (not Stamp.Used) and (Stamp.Time = FileInfo.Time) and (Stamp.Size = FileInfo.Size) then
      begin
        Stamp.Used := true;
        Self.ReusedSongs.Add(Stamp.Song);
      end
      else
      begin //new or changed txt file: send it to a thread to parse it
        NewStamp := TFileStamp.Create();
        NewStamp.Time := FileInfo.Time;
        NewStamp.Size := FileInfo.Size;
        Self.ParsedStamps.AddObject(Key, NewStamp);
        Inc(Self.ParseCount);
        Self.Threads[Self.Thread].AddSong(TxtFile);
        if Self.Thread = Self.CoresAvailable then //each txt to one thread
          Self.Thread := 0
        else
          Inc(Self.Thread)
      end
    end
  end;
end;

{ File of the song database (next to Ultrastar.db) }
function TSongs.CacheFileName(): UTF8String;
begin
  Result := Platform.GetGameUserPath.Append('Ultrastar.songs.db').ToUTF8();
end;

{ Free songs which are not needed anymore (only used if the database is broken) }
procedure TSongs.FreeSongs();
var
  I: integer;
begin
  for I := 0 to Self.SongList.Count - 1 do
    TSong(Self.SongList.Items[I]).Free();
  Self.SongList.Clear();
end;

{ Try to fill SongList from the database. Returns false if there is no valid database. }
function TSongs.LoadFromCache(): boolean;
var
  Cache: TSongCache;
begin
  Result := false;
  Log.BenchmarkStart(2);
  Self.ProgressSong.Folder := 'Loading songs from the database';
  Self.ProgressSong.FolderProcessed := '';
  Self.ProgressSong.Total := 0;
  try
    Cache := TSongCache.Create(Self.CacheFileName());
    try
      Result := Cache.Load(Self.SongList, nil, @Self.ProgressSong);
    finally
      Cache.Free();
    end;
  except
    on E: Exception do
      Log.LogError('Song database could not be read: ' + E.Message, 'TSongs.LoadFromCache');
  end;

  if Result then
  begin
    Log.LogStatus('Loaded ' + IntToStr(Self.SongList.Count) + ' songs from database', 'SongList');
    Self.ProgressSong.Total := Self.SongList.Count; //ScreenMain hides the error popup if Total > 0
    Self.ProgressSong.Folder := '';
    Self.ProgressSong.Finished := true;
    Log.LogBenchmark('Song loading (database)', 2);
  end
  else
    Self.FreeSongs(); //throw away partially loaded data
end;

{ Write SongList to the database }
procedure TSongs.SaveToCache(Stamps: TStringList);
var
  Cache: TSongCache;
begin
  try
    Cache := TSongCache.Create(Self.CacheFileName());
    try
      Cache.Save(Self.SongList, Stamps);
    finally
      Cache.Free();
    end;
  except
    on E: Exception do
      Log.LogError('Song database could not be written: ' + E.Message, 'TSongs.SaveToCache');
  end;
end;

{ Loads the songs of the database without a TSong list of its own: they are used by FindTxts if the
  txt file has not changed. KnownStamps stays nil if there is no usable database. }
procedure TSongs.LoadKnownSongs();
var
  Cache: TSongCache;
  Stamps: TStringList;
  Loaded: TList;
  I: integer;
  Ok: boolean;
begin
  Self.KnownStamps := nil;
  Ok := false;
  Self.ProgressSong.Folder := 'Reading the song database';
  Self.ProgressSong.FolderProcessed := '';
  Self.ProgressSong.Total := 0;
  Stamps := TStringList.Create();
  Stamps.CaseSensitive := true;
  Stamps.OwnsObjects := true;
  Loaded := TList.Create();
  try
    try
      Cache := TSongCache.Create(Self.CacheFileName());
      try
        Ok := Cache.Load(Loaded, Stamps, @Self.ProgressSong);
      finally
        Cache.Free();
      end;
    except
      on E: Exception do
        Log.LogError('Song database could not be read: ' + E.Message, 'TSongs.LoadKnownSongs');
    end;

    if Ok then
    begin
      Stamps.Sorted := true; //for Find()
      Self.KnownStamps := Stamps;
      Stamps := nil;
    end
    else
      for I := 0 to Loaded.Count - 1 do
        TSong(Loaded[I]).Free();
  finally
    Loaded.Free();
    Stamps.Free(); //nil if the stamps are in use
  end;
end;

{ Search the song directories and store the result in the database. Only new and changed txt files
  (other time or size) are parsed, the songs of all other txt files come from the database. }
procedure TSongs.ScanDirs();
var
  I, Processed: integer;
  AllStamps: TStringList;
  Stamp: TFileStamp;
  ScanStart: QWord;
begin
  Log.BenchmarkStart(2);
  Log.LogStatus('Searching for songs', 'SongList');
  Self.ProgressSong.Total := 0;
  Self.ProgressSong.Finished := false;
  Self.ParseCount := 0;
  Self.ReusedCount := 0;
  Self.Thread := 0;
  Self.ReusedSongs := TList.Create();
  Self.ParsedStamps := TStringList.Create();
  Self.ParsedStamps.CaseSensitive := true;
  Self.ParsedStamps.OwnsObjects := true;
  AllStamps := TStringList.Create();
  AllStamps.CaseSensitive := true;
  try
    //songs of the database are only needed if not everything is parsed again
    if not Self.FullParse then
      Self.LoadKnownSongs();
    Self.ProgressSong.Total := 0; //the next phase (txt files found) counts from 0 again
    Self.ProgressSong.FolderProcessed := '';
    ScanStart := GetTickCount64();

    //parser threads are only needed for a scan
    SetLength(Self.Threads, Self.CoresAvailable + 1);
    for I := 0 to Self.CoresAvailable do
      Self.Threads[I] := TSongsParse.Create();

    for I := 0 to UPathUtils.SongPaths.Count - 1 do //find txt files on directories and add songs
    begin
      Self.ProgressSong.Folder := Format(ULanguage.Language.Translate('SING_LOADING_SONGS'), [IPath(UPathUtils.SongPaths[I]).ToNative()]);
      Self.FindTxts(IPath(UPathUtils.SongPaths[I]));
    end;

    if Self.ParseCount > 0 then
    begin
      Self.ProgressSong.Folder := 'Reading new and changed songs';
      Self.ProgressSong.Total := 0; //no counter: the line below shows x / N (the parsing started while the folders were searched)
    end;
    repeat //wait a little to finish parsing last songs
      Processed := 0;
      for I := 0 to Self.CoresAvailable do
        Inc(Processed, Self.Threads[I].GetTxtParsed());
      if Processed < Self.ParseCount then
      begin
        Self.ProgressSong.FolderProcessed := IntToStr(Processed) + ' / ' + IntToStr(Self.ParseCount) + RemainingText(Processed, Self.ParseCount, ScanStart);
        Sleep(5);
      end;
    until Processed >= Self.ParseCount;

    //the unchanged songs come first
    Self.SongList.AddList(Self.ReusedSongs);
    Self.ReusedCount := Self.ReusedSongs.Count;
    for I := 0 to Self.CoresAvailable do
    begin
      Self.SongList.AddList(Self.Threads[I].GetTxts()); //add all songs parsed to main list
      Self.Threads[I].Stop(); //the thread frees itself
    end;

    Log.LogStatus('Search complete: ' + IntToStr(Self.ProgressSong.Total) + ' txt files found, ' +
                  IntToStr(Self.ReusedCount) + ' unchanged (from database), ' +
                  IntToStr(Self.ParseCount) + ' parsed (' +
                  IntToStr(Self.ParseCount - (Self.SongList.Count - Self.ReusedCount)) + ' with errors)', 'SongList');

    //time and size of all txt files for the database. The songs of deleted or changed txt files are not needed anymore
    if Assigned(Self.KnownStamps) then
      for I := 0 to Self.KnownStamps.Count - 1 do
      begin
        Stamp := TFileStamp(Self.KnownStamps.Objects[I]);
        if Stamp.Used then
          AllStamps.AddObject(Self.KnownStamps[I], Stamp)
        else
        begin
          Stamp.Song.Free();
          Stamp.Song := nil;
        end;
      end;
    for I := 0 to Self.ParsedStamps.Count - 1 do
      AllStamps.AddObject(Self.ParsedStamps[I], Self.ParsedStamps.Objects[I]);
    AllStamps.Sorted := true; //for Find()

    Self.ProgressSong.Folder := 'Saving the song database';
    Self.ProgressSong.FolderProcessed := IntToStr(Self.SongList.Count) + ' songs';
    Self.ProgressSong.Total := 0;
    Self.SaveToCache(AllStamps);
    Self.CreateCoverDB();
  finally
    AllStamps.Free(); //does not own the stamps
    Self.ReusedSongs.Free(); //does not own the songs
    Self.ParsedStamps.Free();
    FreeAndNil(Self.KnownStamps);
  end;
  Self.ProgressSong.Folder := '';
  Self.ProgressSong.Total := Self.SongList.Count; //ScreenMain hides the error popup if Total > 0
  Self.ProgressSong.Finished := true;
  Log.LogBenchmark('Song loading', 2);
end;

{ true if the cover database exists and its last update was finished }
function TSongs.CoverDBComplete(): boolean;
var
  Cache: TCoverCache;
begin
  Result := false;
  if not FileExists(Platform.GetGameUserPath.Append('Ultrastar.covers.db').ToNative()) then
    Exit;
  try
    Cache := TCoverCache.Create(Platform.GetGameUserPath.Append('Ultrastar.covers.db').ToUTF8());
    try
      Result := Cache.IsComplete();
    finally
      Cache.Free();
    end;
  except
    on E: Exception do
      Log.LogError('Cover database could not be checked: ' + E.Message, 'TSongs.CoverDBComplete');
  end;
end;

{ Updates the cover database. A cover is created again if the cover file itself is new or changed (other
  time or size than the one stored in the database), or for all covers if all songs are parsed again
  (FullParse). Covers whose file does not exist anymore are removed.
  Several threads load, scale and encode the covers (TCoverEncoder), this thread writes the
  results into the database (SQLite is only used by one thread).
  The database is marked as not complete during the update. If the program is closed before the
  end the next start searches the songs again and continues where it stopped. }
procedure TSongs.CreateCoverDB();
var
  I, Idx, Stored, Written, Removed, ThreadCount, ActiveNow, FTime: integer;
  FSize: int64;
  PoolStart: QWord;
  Cache: TCoverCache;
  Work: TCoverWork;
  Item: TCoverItem;
  Job: TCoverJob;
  Song: TSong;
  CoverPath: IPath;
  Jobs: TList;
  CurrentKeys, StoredStamps: TStringList;
  Key: UTF8String;
  Changed, AllDone: boolean;
begin
  Log.BenchmarkStart(3);
  Log.LogStatus('Updating cover database', 'SongList');
  Self.ProgressSong.Folder := 'Opening the cover database';
  Self.ProgressSong.FolderProcessed := '';
  Self.ProgressSong.Total := 0;
  Stored := 0;
  Written := 0;
  Removed := 0;
  ThreadCount := Max(2, Min(CpuCount.GetLogicalCpuCount() - 1, CoverThreadsMax));
  Jobs := TList.Create();
  CurrentKeys := TStringList.Create();
  CurrentKeys.CaseSensitive := true;
  CurrentKeys.Sorted := true; //for Find()
  StoredStamps := TStringList.Create();
  StoredStamps.CaseSensitive := true;
  StoredStamps.OwnsObjects := true;
  try
    try
      Cache := TCoverCache.Create(Platform.GetGameUserPath.Append('Ultrastar.covers.db').ToUTF8());
      try
        Cache.SetMeta('complete', '0');
        Cache.GetFileStamps(StoredStamps);
        StoredStamps.Sorted := true; //for Find()

        //which covers have to be created? Compare time and size of the cover files with the database
        Self.ProgressSong.Folder := 'Checking the covers';
        for I := 0 to Self.SongList.Count - 1 do
        begin
          if Self.Terminated then
            Break;
          if (I mod 50) = 0 then
          begin
            Self.ProgressSong.Total := I;
            Self.ProgressSong.FolderProcessed := IntToStr(I) + ' / ' + IntToStr(Self.SongList.Count);
          end;
          Song := TSong(Self.SongList.Items[I]);
          if Song.Cover.IsUnset() then
            Continue;
          CoverPath := Song.Path.Append(Song.Cover);
          if not GetFileStamp(CoverPath, FTime, FSize) then
            Continue; //no cover file: the cover is removed from the database below
          Key := CoverPath.ToUTF8();
          if CurrentKeys.Find(Key, Idx) then
            Continue; //several songs use the same cover file
          CurrentKeys.Add(Key);

          Changed := Self.FullParse;
          if not Changed then
          begin
            if StoredStamps.Find(Key, Idx) then
              Changed := (TFileStamp(StoredStamps.Objects[Idx]).Time <> FTime) or
                         (TFileStamp(StoredStamps.Objects[Idx]).Size <> FSize)
            else
              Changed := true; //not in the database
          end;
          if Changed then
          begin
            Job := TCoverJob.Create();
            Job.Key := Key;
            Job.CoverPath := CoverPath;
            Job.Time := FTime;
            Job.Size := FSize;
            Jobs.Add(Job);
          end;
        end;

        if (Jobs.Count > 0) and (not Self.Terminated) then
        begin
          Self.ProgressSong.Folder := 'Creating cover database';
          Self.ProgressSong.Total := 0;
          PoolStart := GetTickCount64();
          Work := TCoverWork.Create(Jobs);
          try
            Work.Active := ThreadCount;
            Cache.BeginBatch();
            for I := 1 to ThreadCount do
              TCoverEncoder.Create(Work); //the threads free themselves

            repeat
              ActiveNow := Work.Active; //read before the results are fetched: if it is 0, everything is in the queue
              Item := Work.Pop();
              while Assigned(Item) do
              begin
                try
                  Cache.Add(Item.Key, Item.Data, Item.Time, Item.Size);
                  Inc(Stored);
                finally
                  Item.Data.Free();
                  Item.Free();
                end;
                Inc(Written);
                if (Written mod 500) = 0 then //commit from time to time
                begin
                  Cache.EndBatch();
                  Cache.BeginBatch();
                end;
                Item := Work.Pop();
              end;

              Self.ProgressSong.Total := Work.Done;
              Self.ProgressSong.FolderProcessed := IntToStr(Work.Done) + ' / ' + IntToStr(Jobs.Count) + RemainingText(Work.Done, Jobs.Count, PoolStart);
              if Self.Terminated then
                Work.Abort := true;
              AllDone := (ActiveNow = 0);
              if not AllDone then
                Sleep(10);
            until AllDone;
            Cache.EndBatch();
          finally
            Work.Abort := true; //only relevant after an exception: the threads must stop before Work is freed
            while Work.Active > 0 do
              Sleep(5);
            Work.Free();
          end;
        end;

        if not Self.Terminated then
        begin
          //remove the covers of files which do not exist anymore
          Self.ProgressSong.Folder := 'Removing unused covers';
          Self.ProgressSong.FolderProcessed := '';
          Self.ProgressSong.Total := 0;
          Cache.BeginBatch();
          for I := 0 to StoredStamps.Count - 1 do
            if not CurrentKeys.Find(StoredStamps[I], Idx) then
            begin
              Cache.Delete(StoredStamps[I]);
              Inc(Removed);
            end;
          Cache.EndBatch();
          Cache.SetMeta('complete', '1');
          Self.ProgressSong.Folder := 'Compacting the cover database';
          Cache.Shrink();
        end;
      finally
        Cache.Free();
      end;
    except
      on E: Exception do
        Log.LogError('Cover database could not be updated: ' + E.Message, 'TSongs.CreateCoverDB');
    end;
  finally
    for I := 0 to Jobs.Count - 1 do
      TCoverJob(Jobs[I]).Free();
    StoredStamps.Free();
    CurrentKeys.Free();
    Jobs.Free();
  end;
  Log.LogStatus(IntToStr(Stored) + ' covers created, ' + IntToStr(Removed) + ' removed (' + IntToStr(ThreadCount) + ' threads)', 'SongList');
  Log.LogBenchmark('Cover database', 3);
end;

{ Cover texture of a song: read from the cover database, or from the file if it is not there }
function TSongs.LoadCoverTexture(Song: TSong): TTexture;
var
  CoverPath: IPath;
begin
  Result := Default(TTexture);
  if Song.Cover.IsUnset() then
    Exit;
  CoverPath := Song.Path.Append(Song.Cover);
  if (not Song.Main) and Self.ProgressSong.Finished then //the covers of categories are theme files
  begin
    try
      if not Assigned(CoverReadDB) then
        CoverReadDB := TCoverCache.Create(Platform.GetGameUserPath.Append('Ultrastar.covers.db').ToUTF8());
      Result := CoverReadDB.LoadTexture(CoverPath);
    except
      on E: Exception do
        Log.LogError('Cover database could not be read: ' + E.Message, 'TSongs.LoadCoverTexture');
    end;
  end;
  if Result.TexNum = 0 then
    Result := UTexture.Texture.LoadTexture(CoverPath);
end;

{ Reads the cover database once from start to end, so the operating system keeps it in its file
  cache. The database is on a slow disk, where reading one cover after the other would mean
  a lot of seeks. A sequential read is much faster. Runs in the songs thread, the program is
  already usable. }
procedure TSongs.WarmUpCoverDB();
const
  BufferSize = 1024 * 1024;
var
  Stream: TBinaryFileStream;
  Buffer: Pointer;
  Count: integer;
begin
  Log.BenchmarkStart(3);
  try
    //fmShareDenyNone: the database may be opened by the main thread at the same time
    Stream := TBinaryFileStream.Create(Platform.GetGameUserPath.Append('Ultrastar.covers.db'), fmOpenRead or fmShareDenyNone);
    try
      GetMem(Buffer, BufferSize);
      try
        repeat
          if Self.Terminated then
            Break;
          Count := Stream.Read(Buffer^, BufferSize);
        until Count <= 0;
      finally
        FreeMem(Buffer);
      end;
    finally
      Stream.Free();
    end;
  except
    on E: Exception do
      Log.LogError('Cover database could not be read in advance: ' + E.Message, 'TSongs.WarmUpCoverDB');
  end;
  Log.LogBenchmark('Cover database read into file cache', 3);
end;

{ Create a new thread to load songs and update main screen with progress.
  The songs are read from the database; the directories are only searched
  if there is no valid database or if ForceScan is set. }
procedure TSongs.Execute();
var
  NeedScan: boolean;
begin
  Self.ProgressSong.Total := 0;
  Self.ProgressSong.Finished := false;
  Self.ProgressSong.CoversPreload := false; //covers are not preloaded anymore, they are in the cover database

  //the song database is only used together with a complete cover database
  NeedScan := Self.ForceScan;
  if not NeedScan then
  begin
    Self.ProgressSong.Folder := 'Checking the cover database';
    NeedScan := not Self.CoverDBComplete();
  end;
  if not NeedScan then
    NeedScan := not Self.LoadFromCache();
  if NeedScan then
    Self.ScanDirs() //the cover database was just written, it is already in the file cache
  else
    Self.WarmUpCoverDB();
  Self.Terminate();
end;

function TSongs.GetLoadProgress(): TProgressSong;
begin
  Result := Self.ProgressSong;
end;

{* Start/stop the covers preloading *}
procedure TSongs.PreloadCovers(Preload: boolean);
begin
  Self.PreloadCover := Preload;
  if Preload then
    RtlEventSetEvent(Self.Event);
end;

(*
 * Comparison functions for sorting
 *)

{ Same result as UTF8CompareText, but without creating new strings for the usual
  case (plain ASCII text). Only if a non-ASCII character is reached before the
  first difference UTF8CompareText is used. }
function FastCompareText(const S1, S2: UTF8String): integer;
var
  I, Len: integer;
  C1, C2: byte;
begin
  Len := Length(S1);
  if Length(S2) < Len then
    Len := Length(S2);
  for I := 1 to Len do
  begin
    C1 := Ord(S1[I]);
    C2 := Ord(S2[I]);
    if (C1 >= 128) or (C2 >= 128) then
    begin
      Result := UTF8CompareText(S1, S2);
      Exit;
    end;
    if (C1 >= 65) and (C1 <= 90) then
      Inc(C1, 32);
    if (C2 >= 65) and (C2 <= 90) then
      Inc(C2, 32);
    if C1 <> C2 then
    begin
      Result := Integer(C1) - Integer(C2);
      Exit;
    end;
  end;
  Result := Length(S1) - Length(S2);
end;

function CompareByEdition(Song1, Song2: Pointer): integer;
begin
  Result := FastCompareText(TSong(Song1).Edition, TSong(Song2).Edition);
end;

function CompareByGenre(Song1, Song2: Pointer): integer;
begin
  Result := FastCompareText(TSong(Song1).Genre, TSong(Song2).Genre);
end;

function CompareByTitle(Song1, Song2: Pointer): integer;
begin
  Result := FastCompareText(TSong(Song1).TitleNoAccent, TSong(Song2).TitleNoAccent);
end;

function CompareByArtist(Song1, Song2: Pointer): integer;
begin
  Result := FastCompareText(TSong(Song1).ArtistNoAccent, TSong(Song2).ArtistNoAccent);
end;

function CompareByFolder(Song1, Song2: Pointer): integer;
begin
  Result := FastCompareText(TSong(Song1).Folder, TSong(Song2).Folder);
end;

function CompareByLanguage(Song1, Song2: Pointer): integer;
begin
  Result := FastCompareText(TSong(Song1).Language, TSong(Song2).Language);
end;

function CompareByYear(Song1, Song2: Pointer): integer;
begin
  if (TSong(Song1).Year > TSong(Song2).Year) then
    Result := 1
  else
    Result := 0;
end;

procedure TSongs.Sort(OrderType: TSortingType);
var
  CompareFunc: TListSortCompare;
begin
  // FIXME: what is the difference between artist and artist2, etc.?
  case OrderType of
    sEdition: // by edition
      CompareFunc := @CompareByEdition;
    sGenre: // by genre
      CompareFunc := @CompareByGenre;
    sTitle: // by title
      CompareFunc := @CompareByTitle;
    sArtist: // by artist
      CompareFunc := @CompareByArtist;
    sFolder: // by folder
      CompareFunc := @CompareByFolder;
    sArtist2: // by artist2
      CompareFunc := @CompareByArtist;
    sLanguage: // by Language
      CompareFunc := @CompareByLanguage;
    sYear: // by Year
      CompareFunc := @CompareByYear;
    sDecade: // by Decade
      CompareFunc := @CompareByYear;
    else
      Log.LogCritical('Unsupported comparison', 'TSongs.Sort');
      Exit; // suppress warning
  end; // case

  // Note: Do not use TList.Sort() as it uses QuickSort which is instable.
  // For example, if a list is sorted by title first and
  // by artist afterwards, the songs of an artist will not be sorted by title anymore.
  // The stable MergeSort guarantees to maintain this order.
  MergeSort(Self.SongList, CompareFunc);
end;

constructor TCatSongs.Create();
begin
  Self.ShowDuets := true;
  Self.ShowCategories := false;
  Self.Sorting := -1;
  Self.VisibleSongs := 0;
  Self.CategoryList := TList.Create();
end;

destructor TCatSongs.Destroy();
begin
  Self.FreeCategories();
  Self.CategoryList.Free();
  inherited;
end;

{ The category entries are not part of Songs.SongList, so nobody else frees them }
procedure TCatSongs.FreeCategories();
var
  I: integer;
begin
  for I := 0 to Self.CategoryList.Count - 1 do
    TSong(Self.CategoryList[I]).Free();
  Self.CategoryList.Clear();
end;

procedure TCatSongs.SortSongs();
begin
  case TSortingType(Self.Sorting) of
    sEdition:
      begin
        Songs.Sort(sTitle);
        Songs.Sort(sArtist);
        Songs.Sort(sEdition);
      end;
    sGenre:
      begin
        Songs.Sort(sTitle);
        Songs.Sort(sArtist);
        Songs.Sort(sGenre);
      end;
    sLanguage:
      begin
        Songs.Sort(sTitle);
        Songs.Sort(sArtist);
        Songs.Sort(sLanguage);
      end;
    sFolder:
      begin
        Songs.Sort(sTitle);
        Songs.Sort(sArtist);
        Songs.Sort(sFolder);
      end;
    sTitle:
        Songs.Sort(sTitle);
    sArtist:
      begin
        Songs.Sort(sTitle);
        Songs.Sort(sArtist);
      end;
    sArtist2:
      begin
        Songs.Sort(sTitle);
        Songs.Sort(sArtist2);
      end;
    sYear:
      begin
        Songs.Sort(sTitle);
        Songs.Sort(sArtist);
        Songs.Sort(sYear);
      end;
    sDecade:
      begin
        Songs.Sort(sTitle);
        Songs.Sort(sArtist);
        Songs.Sort(sYear);
      end;
  end; // case
end;

{* Find global index of all songs from a index of visible songs subgroup  *}
function TCatSongs.FindGlobalIndex(VisibleIndex:integer): integer;
begin
  if (not Self.IsFilterApplied()) or (Self.GetVisibleSongs() = 0) then
    Result := VisibleIndex
  else
  begin
    Result := -1;
    while VisibleIndex >= 0 do
    begin
      Inc(Result);
      if Self.Song[Result].Visible then
        Dec(VisibleIndex);
    end;
  end;
end;

(* Returns the index of a song in the subset of all visible songs *)
function TCatSongs.FindVisibleIndex(Index: integer): integer;
var
  SongIndex: integer;
begin
  if not Self.IsFilterApplied() then
    Result := Index
  else
  begin
    Result := 0;
    for SongIndex := 0 to Index - 1 do
    begin
      if Self.Song[SongIndex].Visible then
        Inc(Result);
    end;
  end;
end;

{* Returns number of visible songs *}
function TCatSongs.GetVisibleSongs(): integer;
begin
  Result := Self.VisibleSongs;
end;

{* Returns if some filter has been applied to song list *}
function TCatSongs.IsFilterApplied(): boolean;
begin
  Result := Self.VisibleSongs < High(Self.Song) + 1;
end;

{* Sets sorting, show or not songs in categories and/or duets refreshing songs array *}
function TCatSongs.Refresh(Sort: integer; Categories: boolean; Duets: boolean): boolean;
var
  I: integer;
  NewSong, NewCategory: TSong;
  CurCategory, CategoryName, tmpCategory: UTF8String;
begin
  Result := false;
  if (Self.VisibleSongs = 0) or (Self.Sorting <> Sort) or (Self.ShowCategories <> Categories) or (Self.ShowDuets <> Duets) then
  begin
    Result := true;
    Self.Selected := 0;
    Self.Sorting := Sort;
    Self.ShowCategories := Categories;
    Self.ShowDuets := Duets;
    Self.CatCount := 0;
    Self.CatNumShow := -1;
    Self.VisibleSongs := 0;
    Self.SortSongs();
    CurCategory := '';
    Self.FreeCategories(); //free the category entries of the previous list
    SetLength(Self.Song, 0);
    //worst case: every song starts a new category; the array is shrunk to the needed size afterwards
    SetLength(Self.Song, 2 * Songs.SongList.Count);
    NewCategory := nil;
    for I := 0 to Songs.SongList.Count - 1 do
    begin
      NewSong := TSong(Songs.SongList[I]);
      if Self.ShowDuets or (not NewSong.isDuet) then //add a new song
      begin
        Inc(Self.VisibleSongs);
        if Self.ShowCategories then
        begin
          CategoryName := '';
          case (TSortingType(Self.Sorting)) of
            sEdition:
              if (CompareText(CurCategory, NewSong.Edition) <> 0) then
                CategoryName := NewSong.Edition;
            sGenre:
              if (CompareText(CurCategory, NewSong.Genre) <> 0) then
                CategoryName := NewSong.Genre;
            sLanguage:
              if (CompareText(CurCategory, NewSong.Language) <> 0) then
                CategoryName := NewSong.Language;
            sTitle:
              if (Length(NewSong.TitleNoAccent) > 0) and (UTF8CompareText(CurCategory, NewSong.TitleNoAccent[1]) <> 0) then
                CategoryName := UTF8UpperCase(NewSong.TitleNoAccent[1]);
            sArtist:
              if (Length(NewSong.ArtistNoAccent) > 0) and (UTF8CompareText(CurCategory, NewSong.ArtistNoAccent[1]) <> 0) then
                CategoryName := UTF8UpperCase(NewSong.ArtistNoAccent[1]);
            sFolder:
              if (UTF8CompareText(CurCategory, NewSong.Folder) <> 0) then
                CategoryName := NewSong.Folder;
            sArtist2:
              { this new sorting puts all songs by the same artist into
                a single category }
              if (UTF8CompareText(CurCategory, NewSong.Artist) <> 0) then
                CategoryName := NewSong.Artist;
            sYear:
            begin
               tmpCategory := IfThen(NewSong.Year <> 0, IntToStr(NewSong.Year), '-');
               if (tmpCategory <> CurCategory) then
                 CategoryName := tmpCategory;
             end;
            sDecade:
            begin
              tmpCategory := IfThen(Length(IntToStr(NewSong.Year)) = 4, UTF8Copy(IntToStr(NewSong.Year), 1, 3)+'0', '-');
              if (tmpCategory <> CurCategory) then
                CategoryName := tmpCategory;
            end;
          end;
          if CategoryName <> '' then //add a new category if needed
          begin
            CurCategory := CategoryName;
            Inc(Self.CatCount);
            NewCategory := TSong.Create();
            Self.CategoryList.Add(NewCategory);
            NewCategory.Artist := CategoryName;
            NewCategory.CatNumber := 0;
            NewCategory.Cover := UCatCovers.CatCovers.GetCover(TSortingType(Self.Sorting), CategoryName);
            NewCategory.Main := true;
            NewCategory.OrderNum := Self.CatCount;
            NewCategory.Visible := true;
            Self.Song[Self.VisibleSongs - 1] := NewCategory;
            Inc(Self.VisibleSongs);
          end;
          Inc(NewCategory.CatNumber);
          NewSong.CatNumber := NewCategory.CatNumber;
          NewSong.OrderNum := Self.CatCount;
          NewSong.Visible := false;
        end
        else
        begin
          NewSong.CatNumber := Self.VisibleSongs;
          NewSong.OrderNum := 0;
          NewSong.Visible := true;
        end;
        NewSong.Main := false;
        Self.Song[Self.VisibleSongs - 1] := NewSong;
      end;
    end;
    SetLength(Self.Song, Self.VisibleSongs);
    UPlaylist.PlayListMan.LoadPlayLists();
  end;
end;

function TCatSongs.SetFilter(FilterStr: UTF8String; Filter: TSongFilter = sfAll): cardinal;
var
  I, J:      integer;
  TmpString: UTF8String;
  WordArray: array of UTF8String;
begin
  Result := 0;
  if FilterStr <> '' then //FIXME required because fails when cancel a search without results
    FilterStr := UCommon.RemoveSpecialChars(FilterStr);

  if FilterStr <> '' then
  begin
    Self.CatNumShow := -2;
    // initialize word array
    SetLength(WordArray, 1);

    // Copy words to SearchStr
    I := Pos(' ', FilterStr);
    while (I <> 0) do
    begin
      WordArray[High(WordArray)] := Copy(FilterStr, 1, I-1);
      SetLength(WordArray, Length(WordArray) + 1);

      FilterStr := TrimLeft(Copy(FilterStr, I+1, Length(FilterStr)-I));
      I := Pos(' ', FilterStr);
    end;

    // Copy last word
    WordArray[High(WordArray)] := FilterStr;

    for I := 0 to High(Song) do
    begin
      if not Song[i].Main then
      begin
        case Filter of
          sfAll:
            TmpString := Song[I].ArtistNoAccent + ' ' + Song[i].TitleNoAccent; //+ ' ' + Song[i].Folder;
          sfTitle:
            TmpString := Song[I].TitleNoAccent;
          sfArtist:
            TmpString := Song[I].ArtistNoAccent;
          else
            TmpString := '';
        end;
        Song[i].Visible := true;
        // Look for every searched word
        for J := 0 to High(WordArray) do
          Song[i].Visible := Song[i].Visible and UTF8ContainsStr(TmpString, WordArray[J]);

        if Song[i].Visible then
          Inc(Result);
      end
      else
        Song[i].Visible := false;
    end
  end
  else
  begin
    Self.CatNumShow := -1;
    for I := 0 to High(Self.Song) do
    begin
      Self.Song[I].Visible := (Self.ShowCategories and Self.Song[I].Main)
        or ((not Self.ShowCategories) and (not Self.Song[I].Main) and (Self.ShowDuets or (not Self.Song[I].IsDuet)));

      if Self.Song[I].Visible then
        Inc(Result);
    end;
  end;
  Self.VisibleSongs := Result;
end;

{* Show songs of a category *}
function TCatSongs.ShowCategory(Index: integer): integer;
var
  I: integer;
begin
  Result := 0;
  Self.CatNumShow := Index;
  Self.VisibleSongs := 0;
  for I := 0 to High(Self.Song) do
  begin
    Self.Song[I].Visible := false;
    if Self.Song[I].OrderNum = Index then
      if Self.Song[I].Main then
      begin
        Result := I;
        Self.VisibleSongs := Self.Song[I].CatNumber
      end
      else
        Self.Song[I].Visible := true
  end
end;

{* Show songs of a playlistt *}
procedure TCatSongs.ShowPlaylist(Index: integer);
var
  I: integer;
begin
  Self.CatNumShow := -3;
  Self.VisibleSongs := Length(UPlaylist.PlayListMan.PlayLists[Index].Items);

  for I := 0 to High(Self.Song) do
    Self.Song[I].Visible := false;

  for I := 0 to Self.VisibleSongs - 1 do
    Self.Song[UPlaylist.PlayListMan.PlayLists[Index].Items[I].SongID].Visible := true;
end;

end.
