cuda_tile.module @m {
  entry @ssd_scan_mamba2_n128_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<f32>>, %arg4: tile<ptr<f32>>, %arg5: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2, %3, %4 = get_tile_block_id : tile<i32>
    %5, %6, %7 = get_tile_block_id : tile<i32>
    %8 = constant <i32: 8> : tile<i32>
    %9 = divi %2, %8 signed : tile<i32>
    %10 = constant <i32: 8> : tile<i32>
    %11 = muli %2, %10 : tile<i32>
    %12 = addi %11, %6 : tile<i32>
    %13 = constant <i32: 8> : tile<i32>
    %14 = muli %9, %13 : tile<i32>
    %15 = addi %14, %6 : tile<i32>
    %16 = constant <i32: 8> : tile<i32>
    %17 = addi %16, %15 : tile<i32>
    %18 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %19 = make_tensor_view %18, shape = [8, 8, 64], strides = [512, 64, 1] : tensor_view<8x8x64xf32, strides=[512, 64, 1]>
    %20 = make_partition_view %19 : partition_view<tile=(1x1x64), padding_value = zero, tensor_view<8x8x64xf32, strides=[512, 64, 1]>, dim_map=[0, 1, 2]>
    %21, %22, %23 = get_tile_block_id : tile<i32>
    %24, %25, %26 = get_tile_block_id : tile<i32>
    %27, %28, %29 = get_tile_block_id : tile<i32>
    %30, %31 = load_view_tko weak %20[%21, %25, %29] token=%0 : partition_view<tile=(1x1x64), padding_value = zero, tensor_view<8x8x64xf32, strides=[512, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x1x64xf32>, token
    %32 = reshape %30 : tile<1x1x64xf32> -> tile<64xf32>
    %33 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %34 = offset %33, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %35 = make_tensor_view %34, shape = [1024, 128], strides = [128, 1] : tensor_view<1024x128xbf16, strides=[128, 1]>
    %36 = make_partition_view %35 : partition_view<tile=(64x32), padding_value = zero, tensor_view<1024x128xbf16, strides=[128, 1]>, dim_map=[0, 1]>
    %37 = assume div_by<16>, %arg3 : tile<ptr<f32>>
    %38 = offset %37, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %39 = make_tensor_view %38, shape = [4096, 128], strides = [128, 1] : tensor_view<4096x128xf32, strides=[128, 1]>
    %40 = make_partition_view %39 : partition_view<tile=(64x32), padding_value = zero, tensor_view<4096x128xf32, strides=[128, 1]>, dim_map=[0, 1]>
    %41 = constant <f32: 0.0> : tile<64x64xf32>
    %42 = constant <i32: 4> : tile<i32>
    %43 = constant <i32: 1> : tile<i32>
    %44 = for %45 in (%1 to %42, step %43) : tile<i32> iter_values(%46 = %41) -> (tile<64x64xf32>) {
      %47, %48 = load_view_tko weak %36[%17, %45] token=%0 : partition_view<tile=(64x32), padding_value = zero, tensor_view<1024x128xbf16, strides=[128, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<64x32xbf16>, token
      %49, %50 = load_view_tko weak %40[%12, %45] token=%0 : partition_view<tile=(64x32), padding_value = zero, tensor_view<4096x128xf32, strides=[128, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<64x32xf32>, token
      %51 = ftof %49 rounding<nearest_even> : tile<64x32xf32> -> tile<64x32xbf16>
      %52 = permute %51 [1, 0] : tile<64x32xbf16> -> tile<32x64xbf16>
      %53 = mmaf %47, %52, %46 : tile<64x32xbf16>, tile<32x64xbf16>, tile<64x64xf32>
      continue %53 : tile<64x64xf32>
    }
    %54 = constant <f32: 0.0> : tile<64xf32>
    %55 = minf %32, %54 : tile<64xf32>
    %56 = exp %55 : tile<64xf32>
    %57 = reshape %56 : tile<64xf32> -> tile<64x1xf32>
    %58 = broadcast %57 : tile<64x1xf32> -> tile<64x64xf32>
    %59 = mulf %44, %58 rounding<nearest_even> : tile<64x64xf32>
    %60 = constant <f32: 0.0> : tile<64x64xf32>
    %61 = constant <i32: 4> : tile<i32>
    %62 = constant <i32: 1> : tile<i32>
    %63 = for %64 in (%1 to %61, step %62) : tile<i32> iter_values(%65 = %60) -> (tile<64x64xf32>) {
      %66, %67 = load_view_tko weak %36[%17, %64] token=%0 : partition_view<tile=(64x32), padding_value = zero, tensor_view<1024x128xbf16, strides=[128, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<64x32xbf16>, token
      %68, %69 = load_view_tko weak %36[%15, %64] token=%0 : partition_view<tile=(64x32), padding_value = zero, tensor_view<1024x128xbf16, strides=[128, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<64x32xbf16>, token
      %70 = permute %68 [1, 0] : tile<64x32xbf16> -> tile<32x64xbf16>
      %71 = mmaf %66, %70, %65 : tile<64x32xbf16>, tile<32x64xbf16>, tile<64x64xf32>
      continue %71 : tile<64x64xf32>
    }
    %72 = iota : tile<64xi32>
    %73 = reshape %72 : tile<64xi32> -> tile<64x1xi32>
    %74 = broadcast %73 : tile<64x1xi32> -> tile<64x64xi32>
    %75 = iota : tile<64xi32>
    %76 = reshape %75 : tile<64xi32> -> tile<1x64xi32>
    %77 = broadcast %76 : tile<1x64xi32> -> tile<64x64xi32>
    %78 = reshape %32 : tile<64xf32> -> tile<64x1xf32>
    %79 = broadcast %78 : tile<64x1xf32> -> tile<64x64xf32>
    %80 = reshape %32 : tile<64xf32> -> tile<1x64xf32>
    %81 = broadcast %80 : tile<1x64xf32> -> tile<64x64xf32>
    %82 = subf %79, %81 rounding<nearest_even> : tile<64x64xf32>
    %83 = constant <f32: 0.0> : tile<64x64xf32>
    %84 = minf %82, %83 : tile<64x64xf32>
    %85 = cmpi greater_than_or_equal %74, %77, signed : tile<64x64xi32> -> tile<64x64xi1>
    %86 = exp %84 : tile<64x64xf32>
    %87 = constant <f32: 0.0> : tile<64x64xf32>
    %88 = select %85, %86, %87 : tile<64x64xi1>, tile<64x64xf32>
    %89 = mulf %63, %88 rounding<nearest_even> : tile<64x64xf32>
    %90 = ftof %89 rounding<nearest_even> : tile<64x64xf32> -> tile<64x64xbf16>
    %91 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %92 = offset %91, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %93 = make_tensor_view %92, shape = [4096, 64], strides = [64, 1] : tensor_view<4096x64xbf16, strides=[64, 1]>
    %94 = make_partition_view %93 : partition_view<tile=(64x64), padding_value = zero, tensor_view<4096x64xbf16, strides=[64, 1]>, dim_map=[0, 1]>
    %95, %96 = load_view_tko weak %94[%12, %1] token=%0 : partition_view<tile=(64x64), padding_value = zero, tensor_view<4096x64xbf16, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<64x64xbf16>, token
    %97 = mmaf %90, %95, %59 : tile<64x64xbf16>, tile<64x64xbf16>, tile<64x64xf32>
    %98 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %99 = offset %98, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %100 = make_tensor_view %99, shape = [8, 1], strides = [1, 1] : tensor_view<8x1xf32, strides=[1, 1]>
    %101 = make_partition_view %100 : partition_view<tile=(1x1), padding_value = zero, tensor_view<8x1xf32, strides=[1, 1]>, dim_map=[0, 1]>
    %102 = constant <i32: 8> : tile<i32>
    %103 = remi %2, %102 signed : tile<i32>
    %104, %105 = load_view_tko weak %101[%103, %1] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<8x1xf32, strides=[1, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xf32>, token
    %106 = broadcast %104 : tile<1x1xf32> -> tile<64x64xf32>
    %107 = ftof %95 rounding<nearest_even> : tile<64x64xbf16> -> tile<64x64xf32>
    %108 = mulf %107, %106 rounding<nearest_even> : tile<64x64xf32>
    %109 = addf %97, %108 rounding<nearest_even> : tile<64x64xf32>
    %110 = assume div_by<16>, %arg5 : tile<ptr<bf16>>
    %111 = offset %110, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %112 = make_tensor_view %111, shape = [4096, 64], strides = [64, 1] : tensor_view<4096x64xbf16, strides=[64, 1]>
    %113 = make_partition_view %112 : partition_view<tile=(64x64), tensor_view<4096x64xbf16, strides=[64, 1]>, dim_map=[0, 1]>
    %114 = ftof %109 rounding<nearest_even> : tile<64x64xf32> -> tile<64x64xbf16>
    %115 = store_view_tko weak %114, %113[%12, %1] token=%0 : tile<64x64xbf16>, partition_view<tile=(64x64), tensor_view<4096x64xbf16, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
